"""
Integration test for bootstrap IPC roundtrip.
"""

import os
import json
import struct
import socket
import subprocess
import sys
import hashlib
from http.client import HTTPConnection
import unittest
from pathlib import Path
import tempfile
import shutil


class TestBootstrapRoundtrip(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.repo_root = Path(__file__).parent.parent.parent.parent
        cls.python = sys.executable

    def setUp(self):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            self.port = probe.getsockname()[1]
        self.temp_dir = tempfile.mkdtemp()
        self.root = Path(self.temp_dir) / "sumire"
        self.root.mkdir()
        (self.root / "Models").mkdir()
        (self.root / "Cache").mkdir()
        (self.root / "Ownership").mkdir()
        (self.root / "Ownership" / "installation.json").write_text('{"id": "test"}')
        (self.root / "profiles" / "models").mkdir(parents=True)
        (self.root / "profiles" / "models" / "oq4e.json").write_text('''{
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
        (self.root / "Models" / "oq4e" / "b1d7aca0dc5f401bf07da858244b37766b6a3d4d").mkdir(parents=True)
        (self.root / "contracts").mkdir(parents=True)
        (self.root / "contracts" / "config.schema.json").write_text('''{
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
        (self.root / "contracts" / "error-codes.json").write_text('{}')
        (self.root / "contracts" / "api-routes.json").write_text('{"allowlist": []}')
        (self.root / "contracts" / "ipc.schema.json").write_text('{}')
        (self.root / "contracts" / "runtime-paths.schema.json").write_text('{}')
        (self.root / "config.json").write_text('{"generation": {}}')

    def tearDown(self):
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def _send_frame(self, sock: socket.socket, frame: dict) -> None:
        data = json.dumps(frame, separators=(",", ":")).encode("utf-8")
        length = struct.pack(">I", len(data))
        sock.sendall(length + data)

    def _recv_response(self, sock: socket.socket, request_id: str) -> dict:
        while True:
            frame = self._recv_frame(sock)
            if frame is None or frame.get("kind") == "response":
                return frame

    def _recv_frame(self, sock: socket.socket) -> dict:
        length_bytes = sock.recv(4)
        if not length_bytes:
            return None
        length = struct.unpack(">I", length_bytes)[0]
        if length > 256 * 1024:
            return None
        data = b""
        while len(data) < length:
            chunk = sock.recv(length - len(data))
            if not chunk:
                return None
            data += chunk
        return json.loads(data.decode("utf-8"))

    def test_hello_status_roundtrip(self):
        sock1, sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

        sock2.settimeout(15)
        env = {
            "SUMIRE_IPC_FD": "0",
            "SUMIRE_PORT": str(self.port),
            "SUMIRE_HOST": "127.0.0.1",
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_SHA256": hashlib.sha256(b"integration-test-key").hexdigest(),
            "SUMIRE_ROOT": str(self.root),
            "SUMIRE_CONFIG_PATH": str(self.root / "config.json"),
            "SUMIRE_PACKAGE_PATH": str(self.repo_root),
            "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
        }

        proc = subprocess.Popen(
            [self.python, "-B", "-m", "sumire.runtime.bootstrap"],
            env={
                **os.environ,
                **env,
            },
            cwd=self.repo_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=sock1,
        )
        sock1.close()

        try:

            ready = self._recv_frame(sock2)
            self.assertIsNotNone(ready)
            self.assertEqual(ready.get("kind"), "event")
            self.assertEqual(ready.get("event"), "runtime.ready")
            self.assertIn("worker_epoch", ready)
            self.assertIn("build", ready)
            http = HTTPConnection("127.0.0.1", self.port, timeout=3)
            self.addCleanup(http.close)
            for path, headers, status in (
                ("/health", {}, 200),
                ("/v1/models", {}, 401),
                ("/v1/models", {"Authorization": "Bearer wrong-key"}, 401),
                ("/v1/models", {"Authorization": "Bearer integration-test-key"}, 200),
                ("/admin/status", {}, 404),
            ):
                with self.subTest(path=path, status=status):
                    http.request("GET", path, headers=headers)
                    reply = http.getresponse()
                    reply.read()
                    self.assertEqual(reply.status, status)

            hello_request = {
                "protocol_version": 1,
                "kind": "request",
                "id": "req-1",
                "method": "runtime.hello",
                "params": {
                    "native_epoch": "native-epoch-1",
                    "installation_id": "12345678-1234-5678-1234-567812345678",
                    "config_path": str(self.root / "config.json"),
                },
            }
            self._send_frame(sock2, hello_request)

            hello_response = self._recv_frame(sock2)
            self.assertIsNotNone(hello_response)
            self.assertEqual(hello_response.get("id"), "req-1")
            self.assertTrue(hello_response.get("ok"))
            self.assertIn("protocol_version", hello_response.get("result", {}))
            self.assertIn("build", hello_response.get("result", {}))
            self.assertIn("config_revision", hello_response.get("result", {}))
            self.assertIn("capabilities", hello_response.get("result", {}))

            status_request = {
                "protocol_version": 1,
                "kind": "request",
                "id": "req-2",
                "method": "runtime.status",
                "params": {},
            }
            self._send_frame(sock2, status_request)

            status_response = self._recv_frame(sock2)
            self.assertIsNotNone(status_response)
            self.assertEqual(status_response.get("id"), "req-2")
            self.assertTrue(status_response.get("ok"))
            result = status_response.get("result", {})
            self.assertIn("state", result)
            self.assertIn("effective", result)
            self.assertIn("active", result)
            self.assertIn("waiting", result)
            self.assertIn("ram", result)
            self.assertIn("model_variant", result)
            self.assertIn("mtp_effective", result)
            self.assertEqual(result.get("state"), "idle_unloaded")

        finally:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            sock1.close()
            sock2.close()

    def test_shutdown(self):
        sock1, sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

        sock2.settimeout(15)
        env = {
            "SUMIRE_IPC_FD": "0",
            "SUMIRE_PORT": str(self.port),
            "SUMIRE_HOST": "127.0.0.1",
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_SHA256": hashlib.sha256(b"integration-test-key").hexdigest(),
            "SUMIRE_ROOT": str(self.root),
            "SUMIRE_CONFIG_PATH": str(self.root / "config.json"),
            "SUMIRE_PACKAGE_PATH": str(self.repo_root),
            "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
        }

        proc = subprocess.Popen(
            [self.python, "-B", "-m", "sumire.runtime.bootstrap"],
            env={
                **os.environ,
                **env,
            },
            cwd=self.repo_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=sock1,
        )
        sock1.close()

        try:

            ready = self._recv_frame(sock2)
            self.assertIsNotNone(ready)
            self.assertEqual(ready.get("event"), "runtime.ready")

            shutdown_request = {
                "protocol_version": 1,
                "kind": "request",
                "id": "req-shutdown",
                "method": "worker.shutdown",
                "params": {"mode": "drain"},
            }
            self._send_frame(sock2, shutdown_request)

            shutdown_response = self._recv_frame(sock2)
            self.assertIsNotNone(shutdown_response)
            self.assertEqual(shutdown_response.get("id"), "req-shutdown")
            self.assertTrue(shutdown_response.get("ok"))

            self.assertEqual(proc.wait(timeout=5), 0)
            with socket.socket() as probe:
                self.assertNotEqual(probe.connect_ex(("127.0.0.1", self.port)), 0)

        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            sock1.close()
            sock2.close()

    def test_parent_close_terminates_worker_without_orphan(self):
        """The worker notices the native side closing its IPC end (EOF) and exits."""
        sock1, sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

        sock2.settimeout(15)
        env = {
            "SUMIRE_IPC_FD": "0",
            "SUMIRE_PORT": str(self.port),
            "SUMIRE_HOST": "127.0.0.1",
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_SHA256": hashlib.sha256(b"integration-test-key").hexdigest(),
            "SUMIRE_ROOT": str(self.root),
            "SUMIRE_CONFIG_PATH": str(self.root / "config.json"),
            "SUMIRE_PACKAGE_PATH": str(self.repo_root),
            "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
        }

        proc = subprocess.Popen(
            [self.python, "-B", "-m", "sumire.runtime.bootstrap"],
            env={
                **os.environ,
                **env,
            },
            cwd=self.repo_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=sock1,
        )
        sock1.close()

        try:
            ready = self._recv_frame(sock2)
            self.assertIsNotNone(ready)
            self.assertEqual(ready.get("event"), "runtime.ready")

            # Closing the parent end gives the worker EOF on its IPC fd.
            sock2.close()
            self.assertEqual(proc.wait(timeout=15), 0)
            with socket.socket() as probe:
                self.assertNotEqual(probe.connect_ex(("127.0.0.1", self.port)), 0)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            sock1.close()
            sock2.close()

    def test_worker_sigkill_yields_parent_eof(self):
        """An unexpected worker death (SIGKILL) reaches the parent as EOF."""
        sock1, sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

        sock2.settimeout(15)
        env = {
            "SUMIRE_IPC_FD": "0",
            "SUMIRE_PORT": str(self.port),
            "SUMIRE_HOST": "127.0.0.1",
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_SHA256": hashlib.sha256(b"integration-test-key").hexdigest(),
            "SUMIRE_ROOT": str(self.root),
            "SUMIRE_CONFIG_PATH": str(self.root / "config.json"),
            "SUMIRE_PACKAGE_PATH": str(self.repo_root),
            "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
        }

        proc = subprocess.Popen(
            [self.python, "-B", "-m", "sumire.runtime.bootstrap"],
            env={
                **os.environ,
                **env,
            },
            cwd=self.repo_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=sock1,
        )
        sock1.close()

        try:
            ready = self._recv_frame(sock2)
            self.assertIsNotNone(ready)
            self.assertEqual(ready.get("event"), "runtime.ready")

            proc.kill()
            self.assertEqual(proc.wait(timeout=5), -9)
            self.assertEqual(sock2.recv(4), b"")  # EOF on the parent read side
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            sock1.close()
            sock2.close()

    def test_not_implemented_stubs(self):
        sock1, sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

        sock2.settimeout(15)
        env = {
            "SUMIRE_IPC_FD": "0",
            "SUMIRE_PORT": str(self.port),
            "SUMIRE_HOST": "127.0.0.1",
            "SUMIRE_DEV_STUB_ENGINE": "1",
            "SUMIRE_API_KEY_SHA256": hashlib.sha256(b"integration-test-key").hexdigest(),
            "SUMIRE_ROOT": str(self.root),
            "SUMIRE_CONFIG_PATH": str(self.root / "config.json"),
            "SUMIRE_PACKAGE_PATH": str(self.repo_root),
            "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
        }

        proc = subprocess.Popen(
            [self.python, "-B", "-m", "sumire.runtime.bootstrap"],
            env={
                **os.environ,
                **env,
            },
            cwd=self.repo_root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=sock1,
        )
        sock1.close()

        try:
            self._recv_frame(sock2)

            # Methods still NOT_IMPLEMENTED
            for method in ["model.import", "model.verify", "cache.clear", "diagnostics.start", "diagnostics.stop"]:
                request = {
                    "protocol_version": 1,
                    "kind": "request",
                    "id": f"req-{method.replace('.', '-')}",
                    "method": method,
                    "params": {},
                }
                self._send_frame(sock2, request)
                response = self._recv_frame(sock2)
                self.assertIsNotNone(response)
                self.assertEqual(response.get("id"), f"req-{method.replace('.', '-')}")
                self.assertFalse(response.get("ok"))
                self.assertEqual(response.get("error", {}).get("code"), "NOT_IMPLEMENTED")

            # engine.prepare - now implemented (requires variant parameter)
            request = {
                "protocol_version": 1,
                "kind": "request",
                "id": "req-engine-prepare",
                "method": "engine.prepare",
                "params": {"variant": "oq4e"},
            }
            self._send_frame(sock2, request)
            response = self._recv_response(sock2, "req-engine-prepare")
            self.assertIsNotNone(response)
            self.assertEqual(response.get("id"), "req-engine-prepare")
            self.assertTrue(response.get("ok"))
            self.assertIn("operation_id", response.get("result", {}))

            # engine.unload - now implemented
            request = {
                "protocol_version": 1,
                "kind": "request",
                "id": "req-engine-unload",
                "method": "engine.unload",
                "params": {},
            }
            self._send_frame(sock2, request)
            response = self._recv_response(sock2, "req-engine-unload")
            self.assertIsNotNone(response)
            self.assertEqual(response.get("id"), "req-engine-unload")
            self.assertTrue(response.get("ok"))

        finally:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            sock1.close()
            sock2.close()


if __name__ == "__main__":
    unittest.main()