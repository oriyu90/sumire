import asyncio
from hashlib import sha256
import os
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from fastapi import HTTPException
from fastapi.testclient import TestClient

from sumire.runtime.config_adapter import RuntimeConfig
from sumire.runtime.engine import EngineManager, TextEnd, TextStart
from sumire.runtime.server import AdmissionController, _ManagedStreamingResponse, create_app


class FakeEngine:
    max_active_requests = 2

    def touch_activity(self):
        pass

    def __init__(self):
        self.runtime_config = RuntimeConfig(generation_temperature=0.4, generation_top_p=0.8,
                                            generation_top_k=32, generation_repetition_penalty=1.17)
        self.options = None
        self.closed = 0

    def get_status(self):
        return {"loaded": True, "variant": "oq4e"}

    async def stream_text(self, variant, prompt, max_tokens, temperature, **options):
        self.options = (temperature, options)
        try:
            yield TextStart(3)
            yield "test"
            yield TextEnd(1, "stop")
        finally:
            self.closed += 1


class TestSampling(unittest.TestCase):
    def test_sampling_defaults_overrides_and_validation(self):
        engine = FakeEngine()
        key = "fixture-test-key"
        env = {"SUMIRE_API_KEY_SHA256": sha256(key.encode()).hexdigest(), "SUMIRE_DEV_STUB_ENGINE": "0"}
        with patch.dict(os.environ, env):
            app = create_app(engine.runtime_config, None, engine)
        with TestClient(app, headers={"Authorization": f"Bearer {key}"}) as client:
            body = {"prompt": "test", "max_tokens": 3}
            reply = client.post("/v1/completions", json=body)
            self.assertEqual(reply.status_code, 200)
            self.assertEqual(engine.options, (0.4, {"top_p": 0.8, "top_k": 32, "repetition_penalty": 1.17}))
            reply = client.post("/v1/completions", json={**body, "stream": True, "temperature": 0,
                                                        "top_p": 0, "top_k": 0, "repetition_penalty": 0})
            self.assertEqual(reply.status_code, 200)
            self.assertIn("data: [DONE]", reply.text)
            self.assertEqual(engine.options, (0, {"top_p": 0, "top_k": 0, "repetition_penalty": 0}))
            self.assertEqual(engine.closed, 2)
            for invalid in ({"top_p": -1}, {"top_k": True}, {"top_k": 101}, {"repetition_penalty": "1.1"}):
                self.assertEqual(client.post("/v1/completions", json={**body, **invalid}).status_code, 400)
            response = client.post("/v1/completions", content=b'{"prompt":"test","temperature":NaN}')
            self.assertEqual(response.status_code, 400)


class TestContextWindow(unittest.TestCase):
    def test_request_at_model_limit_and_overflow_with_exact_counts(self):
        calls = []

        def generate(ids, *, on_token, **_):
            calls.append(len(ids))
            on_token()
            yield "test"

        max_window = 1_048_576
        config = RuntimeConfig(context_max_total_tokens=max_window)
        manager = EngineManager(None, None, None, None, config)
        manager._model = SimpleNamespace(tokenizer=SimpleNamespace(encode_text=lambda p: range(int(p))),
                                         generate=generate)
        manager._current_variant = "oq4e"
        manager._model_context_limit = max_window
        manager._state["engine_loaded"] = True
        try:
            key = "fixture-context-key"
            env = {"SUMIRE_DEV_STUB_ENGINE": "0", "SUMIRE_API_KEY_SHA256": sha256(key.encode()).hexdigest()}
            with patch.dict(os.environ, env):
                app = create_app(config, None, manager)
            with TestClient(app, headers={"Authorization": f"Bearer {key}"}) as client:
                model = client.get("/v1/models").json()["data"][0]
                self.assertEqual(model["context_window"], max_window)
                self.assertEqual(model["model_context_window"], max_window)
                body = {"prompt": str(max_window - 8), "max_tokens": 8}
                reply = client.post("/v1/completions", json=body)
                self.assertEqual(reply.status_code, 200)
                self.assertEqual(reply.json()["usage"]["prompt_tokens"], max_window - 8)
                error = client.post("/v1/completions", json={**body, "max_tokens": 9, "stream": True})
                self.assertEqual(error.status_code, 400)
                self.assertIn("1048576 tokens", error.json()["detail"])

                manager._model_context_limit = 262_144
                self.assertEqual(client.get("/v1/models").json()["data"][0]["context_window"], 262_144)
                self.assertEqual(client.post("/v1/completions", json=body).status_code, 400)
                manager.runtime_config = RuntimeConfig(context_max_total_tokens=131_072)
                self.assertEqual(client.get("/v1/models").json()["data"][0]["context_window"], 131_072)
                self.assertEqual(calls, [max_window - 8])
        finally:
            manager._model = None
            manager.shutdown()


class TestQueueRegression(unittest.IsolatedAsyncioTestCase):
    async def test_disconnect_releases_waiting_budget(self):
        q = AdmissionController(RuntimeConfig(admission_max_waiting_requests=1))
        await q.acquire(None)

        async def disconnected():
            return True

        with self.assertRaises(HTTPException) as err:
            await q.acquire(SimpleNamespace(is_disconnected=disconnected), 100, 300)
        self.assertEqual(err.exception.status_code, 499)
        self.assertEqual(q.state.waiting_requests, 0)
        self.assertEqual(q.state.waiting_input_tokens, 0)
        self.assertEqual(q.state.waiting_payload_bytes, 0)
        self.assertEqual(q.state.active_requests, 1)
        q.release()
        self.assertEqual(q.state.active_requests, 0)

    async def test_reduced_capacity_waits_for_a_slot(self):
        cap = 2
        q = AdmissionController(RuntimeConfig(), max_active_requests=lambda: cap)
        await q.acquire(None)
        await q.acquire(None)
        wait = asyncio.create_task(q.acquire(None))
        try:
            await asyncio.sleep(0)
            self.assertEqual(q.state.waiting_requests, 1)
            cap = 1
            q.release()
            self.assertFalse(wait.done())
            q.release()
            await wait
            self.assertEqual(q.state.active_requests, 1)
            q.release()
            self.assertEqual(q.state.active_requests, 0)
        finally:
            if not wait.done():
                wait.cancel()
                await asyncio.gather(wait, return_exceptions=True)

    async def test_sse_send_failure_before_body_runs_still_releases(self):
        released = []

        async def contents():
            self.fail("did not expect the response body to start")
            yield "not sent"

        async def send(_):
            raise OSError("disconnected")

        async def receive():
            return {"type": "http.disconnect"}

        async def release():
            released.append(True)

        response = _ManagedStreamingResponse(contents(), release, media_type="text/event-stream")
        with self.assertRaises(Exception):
            await response({"type": "http", "asgi": {"spec_version": "2.4"}}, receive, send)
        self.assertEqual(released, [True])


class TestImplicitOutputBudget(unittest.TestCase):
    """Omitted limits resolve to min(configured cap, remaining frame); explicit
    limits are validated strictly against the cap and the total frame."""

    def _setup(self, config):
        captured = []

        def generate(ids, *, on_token, max_tokens, **_):
            captured.append(max_tokens)
            on_token()
            yield "test"

        manager = EngineManager(None, None, None, None, config)
        manager._model = SimpleNamespace(
            tokenizer=SimpleNamespace(encode_text=lambda p: list(range(int(p))),
                                      encode_chat=lambda m: [1, 2, 3, 4]),
            generate=generate,
        )
        manager._current_variant = "oq4e"
        manager._model_context_limit = config.context_max_total_tokens
        manager._state["engine_loaded"] = True
        key = "fixture-budget-key"
        env = {"SUMIRE_DEV_STUB_ENGINE": "0", "SUMIRE_API_KEY_SHA256": sha256(key.encode()).hexdigest()}
        with patch.dict(os.environ, env):
            app = create_app(config, None, manager)
        client = TestClient(app, headers={"Authorization": f"Bearer {key}"})

        def teardown():
            manager._model = None
            manager.shutdown()

        self.addCleanup(teardown)
        return client, captured

    def test_default_uses_the_entire_context_left_after_tokenizing(self):
        for total in (262_144, 1_048_576):
            with self.subTest(total=total):
                client, captured = self._setup(RuntimeConfig(context_max_total_tokens=total))
                reply = client.post("/v1/completions", json={"prompt": "1000"})
                self.assertEqual(reply.status_code, 200)
                self.assertEqual(captured, [total - 1000])
                self.assertEqual(reply.json()["usage"]["completion_tokens"], 1)

    def test_explicit_262144_is_allowed_when_the_context_can_fit_it(self):
        client, captured = self._setup(RuntimeConfig(context_max_total_tokens=524_288))
        reply = client.post("/v1/completions", json={"prompt": "1000", "max_tokens": 262_144})
        self.assertEqual(reply.status_code, 200)
        self.assertEqual(captured, [262_144])

    def test_omitted_limit_clamps_to_the_remaining_frame_for_a_saved_cap(self):
        # A previously saved 4096 cap survives; a long prompt shrinks the
        # implicit budget instead of being rejected.
        config = RuntimeConfig(generation_max_tokens=4096, context_max_total_tokens=8192)
        client, captured = self._setup(config)
        reply = client.post("/v1/completions", json={"prompt": "8000"})
        self.assertEqual(reply.status_code, 200)
        self.assertEqual(captured, [192])  # 8192 - 8000, below the saved cap

    def test_omitted_limit_is_rejected_when_the_prompt_fills_the_frame(self):
        config = RuntimeConfig(generation_max_tokens=4096, context_max_total_tokens=8192)
        client, captured = self._setup(config)
        reply = client.post("/v1/completions", json={"prompt": "8192"})
        self.assertEqual(reply.status_code, 400)
        self.assertIn("8192 tokens", reply.json()["detail"])
        self.assertEqual(captured, [])

    def test_explicit_limit_above_the_cap_is_rejected(self):
        config = RuntimeConfig(generation_max_tokens=4096, context_max_total_tokens=262_144)
        client, captured = self._setup(config)
        reply = client.post("/v1/completions", json={"prompt": "test", "max_tokens": 5000})
        self.assertEqual(reply.status_code, 400)
        self.assertIn("configured maximum", reply.json()["detail"])
        self.assertEqual(captured, [])

    def test_explicit_limit_above_the_frame_is_rejected_without_truncation(self):
        client, captured = self._setup(RuntimeConfig(context_max_total_tokens=262_144))
        reply = client.post("/v1/completions", json={"prompt": "200000", "max_tokens": 100_000})
        self.assertEqual(reply.status_code, 400)
        self.assertIn("262144 tokens", reply.json()["detail"])
        self.assertEqual(captured, [])

    def test_omitted_limit_clamps_in_stream_mode(self):
        config = RuntimeConfig(generation_max_tokens=4096, context_max_total_tokens=8192)
        client, captured = self._setup(config)
        reply = client.post("/v1/completions", json={"prompt": "8000", "stream": True})
        self.assertEqual(reply.status_code, 200)
        self.assertEqual(captured, [192])
        self.assertIn("data: [DONE]", reply.text)

    def test_explicit_null_or_boolean_limit_is_rejected(self):
        # The baseline integer-required rule: an explicit null is not "omitted".
        client, captured = self._setup(RuntimeConfig(context_max_total_tokens=262_144))
        for invalid in ({"max_tokens": None}, {"max_tokens": True}, {"max_tokens": False}):
            reply = client.post("/v1/completions", json={"prompt": "test", **invalid})
            self.assertEqual(reply.status_code, 400, invalid)
        self.assertEqual(captured, [])

    def test_explicit_null_completion_limit_on_chat_is_rejected(self):
        client, captured = self._setup(RuntimeConfig(context_max_total_tokens=262_144))
        reply = client.post("/v1/chat/completions",
                            json={"messages": [{"role": "user", "content": "test"}],
                                  "max_completion_tokens": None})
        self.assertEqual(reply.status_code, 400)
        self.assertEqual(captured, [])


class TestNonStreamDisconnect(unittest.IsolatedAsyncioTestCase):
    """A non-stream generation must not keep the active slot after the client leaves."""

    async def _drive(self, app, key, body, disconnect):
        messages = [{"type": "http.request", "body": body, "more_body": False}]
        sent = []

        async def receive():
            if messages:
                return messages.pop(0)
            if disconnect is not None:
                await disconnect.wait()
                return {"type": "http.disconnect"}
            await asyncio.Future()

        async def send(message):
            sent.append(message)

        scope = {
            "type": "http",
            "asgi": {"version": "3.0", "spec_version": "2.4"},
            "http_version": "1.1",
            "method": "POST",
            "path": "/v1/completions",
            "raw_path": b"/v1/completions",
            "query_string": b"",
            "root_path": "",
            "headers": [(b"authorization", f"Bearer {key}".encode()), (b"content-type", b"application/json")],
            "client": ("127.0.0.1", 5555),
            "server": ("127.0.0.1", 8124),
            "scheme": "http",
        }
        await app(scope, receive, send)
        return next(m["status"] for m in sent if m["type"] == "http.response.start")

    async def test_disconnected_non_stream_client_frees_the_slot(self):
        closed = []
        collecting = asyncio.Event()

        class SlowManager:
            max_active_requests = 1
            runtime_config = RuntimeConfig()

            def touch_activity(self):
                pass

            def get_status(self):
                return {"loaded": True, "variant": "oq4e"}

            async def stream_text(self, variant, prompt, max_tokens, temperature, **options):
                try:
                    yield TextStart(3)
                    yield "first"
                    collecting.set()
                    await asyncio.sleep(0.6)  # long generation window
                    yield "second"
                    yield TextEnd(2, "stop")
                finally:
                    closed.append(True)

        key = "fixture-disconnect-key"
        env = {"SUMIRE_DEV_STUB_ENGINE": "0", "SUMIRE_API_KEY_SHA256": sha256(key.encode()).hexdigest()}
        with patch.dict(os.environ, env):
            app = create_app(RuntimeConfig(), None, SlowManager())

        status = await self._drive(app, key, b'{"prompt": "test"}', disconnect=collecting)
        self.assertEqual(status, 499)
        self.assertEqual(closed, [True])  # the generator was closed on cancellation

        # The freed slot admits the next request; a connected client completes.
        status = await self._drive(app, key, b'{"prompt": "test"}', disconnect=None)
        self.assertEqual(status, 200)
        self.assertEqual(closed, [True, True])
