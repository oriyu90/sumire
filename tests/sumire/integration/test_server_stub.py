"""
Integration test for stub inference API server.
"""

import asyncio
import os
import json
import time
import tempfile
import shutil
import subprocess
import threading
from pathlib import Path
import unittest
from unittest.mock import patch

import sys
sys.path.insert(0, str(Path(__file__).parent.parent.parent.parent))

from sumire.runtime import create_app, RuntimeConfig
from sumire.runtime.paths import SumirePaths


class TestServerStub(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.repo_root = Path(__file__).parent.parent.parent.parent
        cls.temp_dir = tempfile.mkdtemp()
        cls.root = Path(cls.temp_dir) / "sumire"
        cls.root.mkdir()
        (cls.root / "Models").mkdir()
        (cls.root / "Cache").mkdir()
        (cls.root / "Ownership").mkdir()
        (cls.root / "Ownership" / "installation.json").write_text('{"id": "test"}')
        (cls.root / "profiles" / "models").mkdir(parents=True)
        (cls.root / "profiles" / "models" / "oq4e.json").write_text('''{
            "variant": "oq4e",
            "repo": "studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp",
            "revision": "b1d7aca0dc5f401bf07da858244b37766b6a3d4d",
            "status": "verified",
            "bytes": 35215477491,
            "architecture": "qwen4_moe",
            "quantization": "oQ4e-mtp",
            "mtp": true,
            "context_limit": 32768,
            "required_files": ["config.json", "model.safetensors.index.json"],
            "hash_source": "hf_hub"
        }''')
        (cls.root / "contracts").mkdir(parents=True)
        (cls.root / "contracts" / "config.schema.json").write_text('''{
            "$schema": "http://json-schema.org/draft-07/schema#",
            "type": "object",
            "additionalProperties": false,
            "required": ["generation", "admission", "context", "cache", "diagnostics", "api", "logging"],
            "properties": {
                "generation": {"type": "object", "additionalProperties": false, "properties": {}},
                "admission": {"type": "object", "additionalProperties": false, "properties": {}},
                "context": {"type": "object", "additionalProperties": false, "properties": {}},
                "cache": {"type": "object", "additionalProperties": false, "properties": {}},
                "diagnostics": {"type": "object", "additionalProperties": false, "properties": {}},
                "api": {"type": "object", "additionalProperties": false, "properties": {}},
                "logging": {"type": "object", "additionalProperties": false, "properties": {}}
            }
        }''')
        (cls.root / "contracts" / "error-codes.json").write_text('{}')
        (cls.root / "contracts" / "api-routes.json").write_text('{"allowlist": []}')
        (cls.root / "contracts" / "ipc.schema.json").write_text('{}')
        (cls.root / "contracts" / "runtime-paths.schema.json").write_text('{}')
        (cls.root / "config.json").write_text('{"generation": {}}')

        cls.api_key_path = cls.root / "api_key"
        cls.api_key_path.write_text("test-api-key-123")
        cls.api_key_path.chmod(0o600)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.temp_dir, ignore_errors=True)

    def setUp(self):
        self.enterContext(patch.dict(os.environ, {
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_PATH": str(self.api_key_path),
        }))
        os.environ.pop("SUMIRE_API_KEY_SHA256", None)
        self.config = RuntimeConfig()
        self.config.api_port = 0  # Let OS assign
        self.config.api_bind = "127.0.0.1"

    def _make_paths(self):
        class MockPaths:
            root = self.root
            models_dir = self.root / "Models"
            cache_dir = self.root / "Cache"
            logs_dir = Path.home() / "Library" / "Logs" / "sumire" / "Events"
            ownership_dir = self.root / "Ownership"
            config_path = self.root / "config.json"
            package_path = self.repo_root
            installation_id = "12345678-1234-5678-1234-567812345678"
        return MockPaths()

    def test_health_endpoint(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.get("/health")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"status": "ok"})

    def test_models_endpoint(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        # An authenticated request lists the stub model.
        response = client.get("/v1/models")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["object"], "list")
        self.assertEqual(len(data["data"]), 1)
        self.assertEqual(data["data"][0]["id"], "oq4e")

    def test_chat_completions_non_stream(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/chat/completions",
            json={"messages": [{"role": "user", "content": "Hello"}]}
        )
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["object"], "chat.completion")
        self.assertIn("choices", data)
        self.assertEqual(data["choices"][0]["message"]["role"], "assistant")

    def test_chat_completions_stream(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/chat/completions",
            json={"messages": [{"role": "user", "content": "Hello"}], "stream": True}
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.headers["content-type"], "text/event-stream; charset=utf-8")
        content = response.text
        self.assertIn("data:", content)
        self.assertIn("[DONE]", content)

    def test_completions_endpoint(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/completions",
            json={"prompt": "Hello world"}
        )
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["object"], "text_completion")

    def test_messages_endpoint(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/messages",
            json={"messages": [{"role": "user", "content": "Hello"}]}
        )
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["object"], "chat.completion")

    def test_responses_endpoint(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/responses",
            json={"input": "Hello"}
        )
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["object"], "response")

    def test_responses_store_true_rejected(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/responses",
            json={"input": "Hello", "store": True}
        )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["detail"], "RESPONSES_STATELESS_ONLY")

    def test_responses_previous_response_id_rejected(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.post(
            "/v1/responses",
            json={"input": "Hello", "previous_response_id": "resp-123"}
        )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["detail"], "RESPONSES_STATELESS_ONLY")

    def test_unknown_route_returns_404(self):
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.get("/unknown")
        self.assertEqual(response.status_code, 404)

        response = client.post("/v1/embeddings", json={})
        self.assertEqual(response.status_code, 404)

        response = client.get("/admin/status")
        self.assertEqual(response.status_code, 404)

    def test_auth_with_valid_key(self):
        os.environ["SUMIRE_API_KEY_PATH"] = str(self.api_key_path)
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.get(
            "/v1/models",
            headers={"Authorization": "Bearer test-api-key-123"}
        )
        self.assertEqual(response.status_code, 200)

    def test_auth_with_invalid_key(self):
        os.environ["SUMIRE_API_KEY_PATH"] = str(self.api_key_path)
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        response = client.get(
            "/v1/models",
            headers={"Authorization": "Bearer wrong-key"}
        )
        self.assertEqual(response.status_code, 401)

    def test_auth_missing_key(self):
        os.environ["SUMIRE_API_KEY_PATH"] = str(self.api_key_path)
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        client.headers.pop("authorization")
        response = client.get("/v1/models")
        self.assertEqual(response.status_code, 401)

    def test_missing_verifier_fails_closed(self):
        os.environ.pop("SUMIRE_API_KEY_PATH")
        from starlette.testclient import TestClient
        with TestClient(create_app(self.config, self._make_paths())) as client:
            self.assertEqual(client.get("/health").status_code, 200)
            self.assertEqual(client.get("/v1/models").status_code, 401)
        self.config.api_bind = "0.0.0.0"
        with self.assertRaises(ValueError):
            create_app(self.config, self._make_paths())

    def test_no_write_on_normal_request(self):
        """Verify that normal requests don't cause filesystem writes."""
        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        # Check cache dir mtime before
        cache_dir = self.root / "Cache"
        cache_dir.mkdir(parents=True, exist_ok=True)
        before_mtime = cache_dir.stat().st_mtime

        # Make 1000 requests
        for _ in range(1000):
            response = client.post(
                "/v1/chat/completions",
                json={"messages": [{"role": "user", "content": "Hello"}]}
            )
            self.assertEqual(response.status_code, 200)

        after_mtime = cache_dir.stat().st_mtime
        self.assertEqual(before_mtime, after_mtime, "Cache directory mtime should not change on normal requests")

    def test_admission_limits(self):
        """Test admission controller limits."""
        self.config.admission_max_active_requests = 1
        self.config.admission_max_waiting_requests = 2
        self.config.admission_queue_timeout_seconds = 1

        paths = self._make_paths()
        app = create_app(self.config, paths)

        from starlette.testclient import TestClient
        client = TestClient(app, raise_server_exceptions=True, headers={"Authorization": "Bearer test-api-key-123"})

        # First request should succeed
        response = client.post(
            "/v1/chat/completions",
            json={"messages": [{"role": "user", "content": "Hello"}]}
        )
        self.assertEqual(response.status_code, 200)

        # Second request should queue (but we can't easily test concurrent in sync client)
        # Just verify the endpoint works
        response = client.post(
            "/v1/chat/completions",
            json={"messages": [{"role": "user", "content": "Hello 2"}]}
        )
        self.assertEqual(response.status_code, 200)


class TestAdmissionQueue(unittest.IsolatedAsyncioTestCase):
    async def test_fifo_handoff_and_full(self):
        from fastapi import HTTPException
        from sumire.runtime.server import AdmissionController

        admission = AdmissionController(RuntimeConfig(admission_max_waiting_requests=1))
        await admission.acquire(None)
        waiting = asyncio.create_task(admission.acquire(None, 12, 100))
        await asyncio.sleep(0)
        with self.assertRaises(HTTPException) as error:
            await admission.acquire(None)
        self.assertEqual(error.exception.status_code, 503)
        admission.release()
        await asyncio.wait_for(waiting, 1)
        self.assertEqual(admission.state.active_requests, 1)
        self.assertEqual(admission.state.waiting_payload_bytes, 0)
        admission.release()
        self.assertEqual(admission.state.active_requests, 0)

    async def test_timeout_and_cancel_return_queue_budget(self):
        from fastapi import HTTPException
        from sumire.runtime.server import AdmissionController

        admission = AdmissionController(RuntimeConfig(admission_queue_timeout_seconds=0.01))
        await admission.acquire(None)
        with self.assertRaises(HTTPException) as error:
            await admission.acquire(None, 12, 100)
        self.assertEqual(error.exception.detail, "Queue timeout")
        waiting = asyncio.create_task(admission.acquire(None, 12, 100))
        await asyncio.sleep(0)
        waiting.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await waiting
        self.assertEqual(admission.state.waiting_requests, 0)
        self.assertEqual(admission.state.waiting_input_tokens, 0)
        self.assertEqual(admission.state.waiting_payload_bytes, 0)
        self.assertEqual(admission.state.queue, [])
        admission.release()
        self.assertEqual(admission.state.active_requests, 0)


if __name__ == "__main__":
    unittest.main()