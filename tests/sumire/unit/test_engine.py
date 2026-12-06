import asyncio
import threading
import unittest
from types import SimpleNamespace

from sumire.runtime.config_adapter import RuntimeConfig
from sumire.runtime.engine import EngineManager, EngineUnavailable, TextStart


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
