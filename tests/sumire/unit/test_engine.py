import asyncio
import threading
import unittest
from unittest.mock import patch
from pathlib import Path
from types import SimpleNamespace

from sumire.runtime.config_adapter import RuntimeConfig
from sumire.runtime.engine import EngineManager, EngineUnavailable, TextStart


from sumire.runtime.qwen4_text import declared_text_context


class TestModelContext(unittest.TestCase):
    def test_text_limit_ignores_vision_and_requires_a_positive_integer(self):
        model = {"text_config": {"max_position_embeddings": 1_048_576},
                 "vision_config": {"max_position_embeddings": 2304}}
        self.assertEqual(declared_text_context(model), 1_048_576)
        for bad in (None, True, 0, "1048576"):
            with self.assertRaises(ValueError):
                declared_text_context({**model, "text_config": {"max_position_embeddings": bad}})

    def test_load_caps_context_to_checkpoint_and_profile(self):
        control = SimpleNamespace(send_progress=lambda *_: None, _send_event=lambda *_, **__: None)
        paths = SimpleNamespace(cache_dir=Path("unused"))
        manager = EngineManager(paths, None, None, control, RuntimeConfig(context_max_total_tokens=1_048_576))
        try:
            for declared, profile in ((524_288, 1_048_576), (1_048_576, 524_288)):
                op = manager._create_operation("oq4e")
                model = SimpleNamespace(context_limit=declared, mtp_enabled=False)
                with patch.dict("os.environ", {"SUMIRE_DEV_STUB_ENGINE": "0"}), \
                        patch("sumire.runtime.engine.Qwen4TextModel", return_value=model):
                    manager._load(op, Path("fixture-revision"), "off", profile)
                self.assertEqual(manager.get_status()["effective_context_limit"], 524_288)
        finally:
            manager._model = None
            manager.shutdown()


class TestEngineShutdown(unittest.IsolatedAsyncioTestCase):
    async def run_active_generation(self, immediate):
        generating = threading.Event()
        release_token = threading.Event()
        closed = threading.Event()

        def generate(*args, **kwargs):
            generating.set()
            try:
                if not release_token.wait(3):
                    raise AssertionError("test never released the running generator")
                kwargs["on_token"]()
                yield "2"
            finally:
                closed.set()

        engine = EngineManager(None, None, None, None, RuntimeConfig())
        engine._model = SimpleNamespace(tokenizer=SimpleNamespace(encode_chat=lambda _: [1]), generate=generate)
        engine._current_variant = "oq4e"
        engine._state["engine_loaded"] = True
        try:
            active = asyncio.create_task(engine.generate_chat("oq4e", [], 8, 0))
            self.assertTrue(await asyncio.to_thread(generating.wait, 2))
            engine.begin_shutdown(immediate=immediate)
            with self.assertRaises(EngineUnavailable):
                await engine.generate_chat("oq4e", [], 8, 0)
            release_token.set()
            if immediate:
                with self.assertRaises(EngineUnavailable):
                    await asyncio.wait_for(active, 2)
            else:
                self.assertEqual(await asyncio.wait_for(active, 2), ("2", 1, 1))
            self.assertTrue(closed.is_set())
        finally:
            release_token.set()
            engine._model = None
            engine.shutdown()

    async def test_drain_finishes_active_generation(self):
        await self.run_active_generation(immediate=False)

    async def test_immediate_stops_active_generator(self):
        await self.run_active_generation(immediate=True)

    async def test_generation_metrics_exclude_first_decode_token_and_abandoned_requests(self):
        events = []

        def generate(*args, **kwargs):
            kwargs["on_cached_tokens"](2)
            for part in ("first", "second"):
                kwargs["on_token"]()
                yield part

        control = SimpleNamespace(_send_event=lambda event, **data: events.append((event, data)))
        engine = EngineManager(None, None, None, control, RuntimeConfig())
        engine._model = SimpleNamespace(tokenizer=SimpleNamespace(encode_chat=lambda _: [1, 2, 3]), generate=generate)
        engine._current_variant = "oq4e"
        engine._state["engine_loaded"] = True
        try:
            stream = engine.stream_text("oq4e", [], 8, 0)
            self.assertEqual(await anext(stream), TextStart(3))
            self.assertEqual(await anext(stream), "first")
            await stream.aclose()
            self.assertEqual(events, [])

            result = await engine.generate_chat("oq4e", [], 8, 0)
            self.assertEqual(result, ("firstsecond", 3, 2))
            (event, data), = events
            self.assertEqual(event, "telemetry.completed")
            self.assertEqual(set(data), {"progress"})
            metric = data["progress"]
            self.assertEqual(set(metric), {"input_tokens", "cached_tokens", "decode_tokens", "prefill_seconds", "decode_seconds"})
            self.assertEqual((metric["input_tokens"], metric["cached_tokens"], metric["decode_tokens"]), (3, 2, 1))
            self.assertGreaterEqual(metric["prefill_seconds"], 0)
            self.assertGreaterEqual(metric["decode_seconds"], 0)
        finally:
            engine._model = None
            engine.shutdown()

    async def test_closing_stream_releases_model_for_next_request(self):
        closed = threading.Event()

        def generate(*args, **kwargs):
            try:
                kwargs["on_token"]()
                yield "two"
            finally:
                closed.set()

        engine = EngineManager(None, None, None, None, RuntimeConfig())
        engine._model = SimpleNamespace(tokenizer=SimpleNamespace(encode_chat=lambda _: [1]), generate=generate)
        engine._current_variant = "oq4e"
        engine._state["engine_loaded"] = True
        try:
            stream = engine.stream_text("oq4e", [], 8, 0)
            self.assertIsInstance(await anext(stream), TextStart)
            self.assertEqual(await anext(stream), "two")
            await stream.aclose()
            self.assertTrue(closed.is_set())
            self.assertEqual(await engine.generate_chat("oq4e", [], 8, 0), ("two", 1, 1))
        finally:
            engine._model = None
            engine.shutdown()
