"""Idle residency tests for SUMIRE_MODEL_IDLE_MINUTES (CPU/mock only).

Covers: strict env parsing, idle release with identity retention, watcher
timeout, busy guards (generation/loading/shutdown), resident mode (0),
explicit unload vs idle release distinction, single shared reload on the next
authenticated inference, /health and /v1/models side-effect freedom, auth and
unknown-model routing, and IPC observability of the idle state.
"""

from hashlib import sha256
import json
import os
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from fastapi.testclient import TestClient

from sumire.runtime.bootstrap import _make_handlers
from sumire.runtime.config_adapter import RuntimeConfig
from sumire.runtime.engine import EngineManager, parse_idle_minutes
from sumire.runtime.profiles import ProfileRegistry
from sumire.runtime.server import create_app


def write_profile(directory: Path, variant: str = "oq4e", revision: str = "rev1") -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / f"{variant}.json").write_text(json.dumps({
        "variant": variant, "repo": "sumire/test", "revision": revision,
        "status": "verified", "bytes": 1024, "architecture": "qwen4",
        "quantization": "4bit", "mtp": False, "context_limit": 8192,
        "required_files": ["model.safetensors"], "hash_source": "test",
    }), encoding="utf-8")
    return directory


class RecordingControl:
    def __init__(self):
        self.events = []
        self.lock = threading.Lock()

    def _record(self, item):
        with self.lock:
            self.events.append(item)

    def send_progress(self, operation_id, phase, progress):
        self._record(("progress", phase))

    def _send_event(self, event, **kwargs):
        self._record((event, kwargs))

    def names(self):
        with self.lock:
            return [name for name, _ in self.events]

    def event_names(self):
        with self.lock:
            return [name for name, _ in self.events if name != "progress"]

    def event_kwargs(self, name):
        with self.lock:
            return [kwargs for event_name, kwargs in self.events if event_name == name]


def make_model(builds: list):
    def generate(ids, *, on_token, **kwargs):
        builds.append(("generate", len(ids)))
        on_token()
        yield "ok"

    return SimpleNamespace(
        context_limit=8192, mtp_enabled=False,
        model=SimpleNamespace(close=lambda: builds.append(("close", None))),
        tokenizer=SimpleNamespace(encode_text=lambda p: [1, 2], encode_chat=lambda m: [1, 2]),
        generate=generate,
    )


class IdleFixture(unittest.TestCase):
    """Manager with verified profiles on disk, a mocked model, and a recorded control."""

    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="sumire-idle-")))
        self.models_dir = self.tmp / "Models"
        write_profile(self.tmp / "profiles" / "models")
        (self.models_dir / "oq4e" / "rev1").mkdir(parents=True)
        self.paths = SimpleNamespace(models_dir=self.models_dir, cache_dir=self.tmp / "cache")
        self.profiles = ProfileRegistry(self.tmp / "profiles" / "models")
        self.control = RecordingControl()
        self.builds = []
        self.config = RuntimeConfig()

    def make_manager(self, idle_minutes=1):
        manager = EngineManager(self.paths, self.profiles, None, self.control, self.config,
                                idle_minutes=idle_minutes)
        self.addCleanup(manager.shutdown)
        return manager

    def load_manager(self, manager):
        """Load through the public prepare path with a mocked model."""
        result = manager.prepare("oq4e", mtp="off")
        self.assertNotIn("error", result)
        deadline = time.monotonic() + 5
        while not manager.get_status()["loaded"] and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertTrue(manager.get_status()["loaded"])

    def constructions(self):
        return len([b for b in self.builds if b[0] == "construct"])

    def expire_idle(self, manager):
        manager.idle_seconds = 0.2
        with manager._lock:
            manager._last_activity = time.monotonic() - 10

    def expire_and_release(self, manager):
        """Expire the countdown and settle the release (the watcher may win the race)."""
        self.expire_idle(manager)
        if not manager.check_idle_release():
            deadline = time.monotonic() + 5
            while "engine.idle_unloaded" not in self.control.event_names():
                if time.monotonic() >= deadline:
                    self.fail("idle release did not happen")
                time.sleep(0.02)
        # Production-like countdown again: the test release must not re-fire
        # between a reload and the assertions that follow it.
        manager.idle_seconds = 60.0


class TestParseIdleMinutes(unittest.TestCase):
    def test_unset_zero_and_plain_integers(self):
        self.assertEqual(parse_idle_minutes(None), 0)
        self.assertEqual(parse_idle_minutes(""), 0)
        self.assertEqual(parse_idle_minutes("0"), 0)
        self.assertEqual(parse_idle_minutes("1"), 1)
        self.assertEqual(parse_idle_minutes("60"), 60)
        self.assertEqual(parse_idle_minutes("1440"), 1440)

    def test_rejects_non_integer_ascii_and_out_of_range(self):
        for bad in ("1.5", "0.5", "+5", "-1", "1e2", "abc", "\uff11\uff14\uff14", "1441", "99999"):
            with self.assertRaises(ValueError, msg=bad):
                parse_idle_minutes(bad)


class TestIdleRelease(IdleFixture):
    def prepared(self, idle_minutes=1):
        manager = self.make_manager(idle_minutes=idle_minutes)
        with patch.dict(os.environ, {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                patch("sumire.runtime.engine.Qwen4TextModel",
                      side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                   make_model(self.builds))[1]):
            self.load_manager(manager)
        return manager

    def test_idle_release_frees_model_and_keeps_identity(self):
        manager = self.prepared()
        self.assertFalse(manager.check_idle_release())  # countdown just restarted by the load
        self.expire_and_release(manager)
        status = manager.get_status()
        self.assertFalse(status["loaded"])
        self.assertTrue(status["idle_released"])
        self.assertEqual(status["idle_variant"], "oq4e")
        self.assertEqual(status["idle_model_context_limit"], 8192)
        self.assertIn(("close", None), self.builds)
        events = self.control.event_names()
        self.assertIn("engine.ready", events)
        self.assertIn("engine.idle_unloaded", events)
        idle_kwargs = self.control.event_kwargs("engine.idle_unloaded")[0]
        self.assertEqual(idle_kwargs.get("progress", {}).get("model_idle_minutes"), 1)
        self.assertEqual(idle_kwargs.get("variant"), "oq4e")

    def test_watcher_thread_releases_after_real_timeout(self):
        manager = self.prepared()
        manager.idle_seconds = 0.2
        manager.touch_activity()  # wake the watcher so it recomputes its deadline
        self.expire_idle(manager)
        deadline = time.monotonic() + 5
        while "engine.idle_unloaded" not in self.control.event_names() and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertTrue(manager.get_status()["idle_released"])
        self.assertIn("engine.idle_unloaded", self.control.event_names())

    def test_no_release_while_generating_or_loading(self):
        manager = self.prepared()
        with manager._lock:
            manager._active_generation = 1  # busy before the countdown can expire
        self.expire_idle(manager)
        self.assertFalse(manager.check_idle_release())
        with manager._lock:
            manager._active_generation = 0
            manager._loading = True
        self.assertFalse(manager.check_idle_release())
        with manager._lock:
            manager._loading = False
        manager.begin_shutdown(immediate=True)  # takes the lock itself
        self.assertFalse(manager.check_idle_release())

    def test_resident_when_zero_never_releases(self):
        manager = self.prepared(idle_minutes=0)
        with manager._lock:
            manager._last_activity = time.monotonic() - 10_000
        self.assertFalse(manager.check_idle_release())
        status = manager.get_status()
        self.assertEqual(status["idle_release_minutes"], 0)
        self.assertTrue(status["loaded"])

    def test_retained_mtp_on_serializes_reload(self):
        config = RuntimeConfig(admission_max_active_requests=4)
        manager = EngineManager(self.paths, self.profiles, None, self.control, config, idle_minutes=1)
        self.addCleanup(manager.shutdown)
        manager._retained = ("oq4e", "on", 8192)
        self.assertEqual(manager.max_active_requests, 1)
        manager._retained = ("oq4e", "off", 8192)
        self.assertEqual(manager.max_active_requests, 4)

    def test_explicit_unload_differs_from_idle_release(self):
        manager = self.prepared()
        self.assertEqual(manager.unload(), {"ok": True})
        status = manager.get_status()
        self.assertFalse(status["idle_released"])
        self.assertIsNone(status["idle_variant"])
        events = self.control.event_names()
        self.assertIn("engine.unloaded", events)
        self.assertNotIn("engine.idle_unloaded", events)
        result = manager.ensure_loaded()
        self.assertIn("error", result)  # explicit unload does not auto-reload

    def test_ensure_loaded_reloads_same_variant_and_mtp_once(self):
        manager = self.prepared()
        self.expire_and_release(manager)
        with patch.dict(os.environ, {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                patch("sumire.runtime.engine.Qwen4TextModel",
                      side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                   make_model(self.builds))[1]):
            result = manager.ensure_loaded()
            self.assertEqual(result.get("state"), "loading")
            self.assertTrue(manager.await_load(result["operation_id"], timeout=5))
        status = manager.get_status()
        self.assertTrue(status["loaded"])
        self.assertEqual(status["variant"], "oq4e")
        self.assertEqual(status["mtp"], "off")
        self.assertFalse(status["idle_released"])
        self.assertEqual(self.constructions(), 2)  # initial load + exactly one reload
        events = self.control.event_names()
        self.assertIn("engine.reloading", events)
        self.assertLess(events.index("engine.idle_unloaded"), events.index("engine.reloading"))
        self.assertLess(events.index("engine.reloading"),
                        len(events) - 1 - events[::-1].index("engine.ready"))

    def test_wakeup_during_release_orders_close_before_reload_and_notifications(self):
        manager = self.prepared()
        closing = threading.Event()
        allow_close = threading.Event()
        release_model = manager._release_model

        def slow_release():
            closing.set()
            if not allow_close.wait(5):
                raise RuntimeError("test did not release the model")
            release_model()

        with patch.object(manager, "_release_model", side_effect=slow_release), \
                patch.dict(os.environ, {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                patch("sumire.runtime.engine.Qwen4TextModel",
                      side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                   make_model(self.builds))[1]):
            self.expire_idle(manager)
            releaser = threading.Thread(target=manager.check_idle_release, daemon=True)
            releaser.start()
            try:
                self.assertTrue(closing.wait(5))
                self.assertIn("error", manager.unload())  # no overlapping manual release
                result = manager.ensure_loaded()
                self.assertEqual(result.get("state"), "loading")
                self.assertEqual(self.constructions(), 1)
            finally:
                manager.idle_seconds = 60
                allow_close.set()
                releaser.join(5)
            self.assertTrue(manager.await_load(result["operation_id"], timeout=5))
            manager._executor.submit(lambda: None).result(5)  # capture emitted events
        self.assertEqual(self.builds, [("construct", None), ("close", None), ("construct", None)])
        self.assertEqual(self.control.event_names(), [
            "engine.ready", "engine.idle_unloaded", "engine.reloading", "engine.ready",
        ])
        self.assertTrue(manager.get_status()["loaded"])

    def test_concurrent_ensure_loaded_shares_a_single_load(self):
        manager = self.prepared()
        self.expire_and_release(manager)
        results = {}
        barrier = threading.Barrier(2)

        def call(tag):
            barrier.wait(timeout=2)
            results[tag] = manager.ensure_loaded()

        with patch.dict(os.environ, {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                patch("sumire.runtime.engine.Qwen4TextModel",
                      side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                   make_model(self.builds))[1]):
            threads = [threading.Thread(target=call, args=(i,), daemon=True) for i in range(2)]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=5)
            for result in results.values():
                self.assertIn(result.get("state"), ("loading", "loaded"))
            operation_ids = {r["operation_id"] for r in results.values() if r.get("state") == "loading"}
            self.assertLessEqual(len(operation_ids), 1)  # at most one load operation started
            deadline = time.monotonic() + 5
            while not manager.get_status()["loaded"] and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(manager.get_status()["loaded"])
        self.assertEqual(self.constructions(), 2)  # never more than one reload


class TestServerIdleResidency(IdleFixture):
    KEY = "fixture-idle-key"

    def setUp(self):
        super().setUp()
        self.manager = self.make_manager(idle_minutes=1)
        env = {"SUMIRE_DEV_STUB_ENGINE": "0",
               "SUMIRE_API_KEY_SHA256": sha256(self.KEY.encode()).hexdigest()}
        self.env_patch = patch.dict(os.environ, env)
        self.model_patch = patch("sumire.runtime.engine.Qwen4TextModel",
                                 side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                              make_model(self.builds))[1])
        self.env_patch.start()
        self.model_patch.start()
        self.addCleanup(self.env_patch.stop)
        self.addCleanup(self.model_patch.stop)
        self.app = create_app(self.config, self.paths, self.manager)
        self.client = TestClient(self.app, headers={"Authorization": f"Bearer {self.KEY}"})
        self.addCleanup(self.client.close)
        self.load_manager(self.manager)

    def release_idle(self):
        self.expire_and_release(self.manager)

    def test_health_and_model_list_do_not_load_or_extend_timer(self):
        before = self.manager._last_activity
        reply = self.client.get("/health")
        self.assertEqual(reply.status_code, 200)
        self.assertEqual(reply.json(), {"status": "ok"})
        reply = self.client.get("/v1/models")
        self.assertEqual(reply.status_code, 200)
        self.assertEqual([m["id"] for m in reply.json()["data"]], ["oq4e"])
        self.assertEqual(self.manager._last_activity, before)
        self.assertEqual(self.constructions(), 1)

    def test_auth_failure_does_not_load_or_extend_timer(self):
        before = self.manager._last_activity
        anonymous = TestClient(self.app)
        self.addCleanup(anonymous.close)
        reply = anonymous.post("/v1/completions", json={"prompt": "hi", "max_tokens": 4})
        self.assertEqual(reply.status_code, 401)
        reply = anonymous.get("/v1/models")
        self.assertEqual(reply.status_code, 401)
        self.assertEqual(self.manager._last_activity, before)
        self.assertEqual(self.constructions(), 1)

    def test_idle_release_keeps_model_id_then_same_request_reloads_once(self):
        self.release_idle()
        reply = self.client.get("/v1/models")
        self.assertEqual([m["id"] for m in reply.json()["data"]], ["oq4e"])
        self.assertEqual(self.constructions(), 1)  # the list itself does not reload

        body = {"prompt": "hi", "max_tokens": 4}
        first = self.client.post("/v1/completions", json=body)
        self.assertEqual(first.status_code, 200)
        self.assertEqual(first.json()["usage"]["prompt_tokens"], 2)
        self.assertEqual(self.constructions(), 2)  # exactly one reload for the request
        events = self.control.event_names()
        self.assertIn("engine.reloading", events)
        self.assertEqual(events.count("engine.idle_unloaded"), 1)
        self.assertGreaterEqual(events.count("engine.ready"), 2)

        second = self.client.post("/v1/completions", json=body)
        self.assertEqual(second.status_code, 200)
        self.assertEqual(second.json()["usage"]["prompt_tokens"], 2)
        self.assertEqual(self.constructions(), 2)  # no further reload while active

    def test_unknown_model_after_idle_does_not_reload(self):
        self.release_idle()
        reply = self.client.post("/v1/completions",
                                 json={"model": "other", "prompt": "hi", "max_tokens": 4})
        self.assertEqual(reply.status_code, 404)
        self.assertEqual(self.constructions(), 1)
        self.assertTrue(self.manager.get_status()["idle_released"])

    def test_streaming_request_after_idle_reload(self):
        self.release_idle()
        reply = self.client.post("/v1/completions", json={"prompt": "hi", "max_tokens": 4, "stream": True})
        self.assertEqual(reply.status_code, 200)
        self.assertIn("data: [DONE]", reply.text)
        self.assertEqual(self.constructions(), 2)

    def test_concurrent_requests_after_idle_share_one_reload(self):
        self.release_idle()
        replies = []

        def post():
            replies.append(self.client.post("/v1/completions", json={"prompt": "hi", "max_tokens": 4}))

        threads = [threading.Thread(target=post, daemon=True) for _ in range(2)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=10)
        self.assertEqual(len(replies), 2)
        for reply in replies:
            self.assertEqual(reply.status_code, 200)
        self.assertEqual(self.constructions(), 2)

    def test_explicit_unload_blocks_auto_reload(self):
        self.manager.unload()
        reply = self.client.post("/v1/completions", json={"prompt": "hi", "max_tokens": 4})
        self.assertEqual(reply.status_code, 503)
        self.assertEqual(self.constructions(), 1)
        reply = self.client.get("/v1/models")
        self.assertEqual(reply.json()["data"], [])


class TestRuntimeStatusObservability(IdleFixture):
    def test_status_reports_idle_settings_and_release(self):
        manager = self.make_manager(idle_minutes=7)
        handlers = _make_handlers(self.paths, self.profiles, None, self.control, self.config, manager)
        with patch.dict(os.environ, {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                patch("sumire.runtime.engine.Qwen4TextModel",
                      side_effect=lambda *a, **k: (self.builds.append(("construct", None)),
                                                   make_model(self.builds))[1]):
            self.load_manager(manager)
        status = handlers["runtime.status"]({})
        self.assertEqual(status["model_idle_minutes"], 7)
        self.assertFalse(status["idle_released"])

        self.expire_idle(manager)
        self.assertTrue(manager.check_idle_release())
        status = handlers["runtime.status"]({})
        self.assertEqual(status["model_idle_minutes"], 7)
        self.assertTrue(status["idle_released"])


if __name__ == "__main__":
    unittest.main()
