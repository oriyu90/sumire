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
