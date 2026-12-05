"""
Unit tests for control protocol.
"""

import json
import struct
import socket
import threading
import time
import unittest
from unittest.mock import Mock, patch, MagicMock
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).parent.parent.parent.parent))

from sumire.runtime.control import (
    ControlProtocol,
    IpcFrame,
    CONTROL_PROTOCOL_VERSION,
    MAX_FRAME_BYTES,
    create_error_response,
)
from sumire.runtime.paths import SumirePaths, BootstrapError


class TestControlProtocol(unittest.TestCase):
    def setUp(self):
        self.sock1, self.sock2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)

    def tearDown(self):
        self.sock1.close()
        self.sock2.close()

    def _send_frame(self, sock: socket.socket, frame: IpcFrame) -> None:
        data = json.dumps({
            "protocol_version": frame.protocol_version,
            "kind": frame.kind,
            "id": frame.id,
            "method": frame.method,
            "params": frame.params,
            "ok": frame.ok,
            "result": frame.result,
            "error": frame.error,
            "event": frame.event,
            "worker_epoch": frame.worker_epoch,
            "build": frame.build,
            "operation_id": frame.operation_id,
            "phase": frame.phase,
            "progress": frame.progress,
        }, separators=(",", ":")).encode("utf-8")
        length = struct.pack(">I", len(data))
        sock.sendall(length + data)

    def _recv_frame(self, sock: socket.socket) -> IpcFrame:
        length_bytes = sock.recv(4)
        length = struct.unpack(">I", length_bytes)[0]
        data = sock.recv(length)
        obj = json.loads(data.decode("utf-8"))
        return IpcFrame(
            protocol_version=obj["protocol_version"],
            kind=obj["kind"],
            id=obj.get("id"),
            method=obj.get("method"),
            params=obj.get("params"),
            ok=obj.get("ok"),
            result=obj.get("result"),
            error=obj.get("error"),
            event=obj.get("event"),
            worker_epoch=obj.get("worker_epoch"),
            build=obj.get("build"),
            operation_id=obj.get("operation_id"),
            phase=obj.get("phase"),
            progress=obj.get("progress"),
        )

    def test_frame_roundtrip(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        def handler(params):
            return {"echo": params.get("value", "")}

        control.register_handler("test.echo", handler)

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        request = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="request",
            id="req-1",
            method="test.echo",
            params={"value": "hello"},
        )
        self._send_frame(self.sock2, request)

        response = self._recv_frame(self.sock2)
        self.assertEqual(response.id, "req-1")
        self.assertTrue(response.ok)
        self.assertEqual(response.result, {"echo": "hello"})

        control.shutdown()
        thread.join(timeout=1)

    def test_idempotency_cache(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        call_count = [0]

        def handler(params):
            call_count[0] += 1
            return {"count": call_count[0]}

        control.register_handler("test.count", handler)

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        request = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="request",
            id="req-same",
            method="test.count",
            params={},
        )
        self._send_frame(self.sock2, request)
        resp1 = self._recv_frame(self.sock2)

        self._send_frame(self.sock2, request)
        resp2 = self._recv_frame(self.sock2)

        self.assertEqual(resp1.result, resp2.result)
        self.assertEqual(call_count[0], 1)

        control.shutdown()
        thread.join(timeout=1)

    def test_unknown_method_returns_not_implemented(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        request = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="request",
            id="req-1",
            method="unknown.method",
            params={},
        )
        self._send_frame(self.sock2, request)

        response = self._recv_frame(self.sock2)
        self.assertEqual(response.id, "req-1")
        self.assertFalse(response.ok)
        self.assertEqual(response.error["code"], "NOT_IMPLEMENTED")

        control.shutdown()
        thread.join(timeout=1)

    def test_oversized_frame_rejected(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        large_params = {"data": "x" * (MAX_FRAME_BYTES + 1000)}
        request = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="request",
            id="req-1",
            method="test.echo",
            params=large_params,
        )
        self._send_frame(self.sock2, request)

        response = self._recv_frame(self.sock2)
        self.assertFalse(response.ok)
        self.assertEqual(response.error["code"], "CONTROL_PROTOCOL_ERROR")

        control.shutdown()
        thread.join(timeout=1)

    def test_wrong_protocol_version_rejected(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        data = json.dumps({
            "protocol_version": 999,
            "kind": "request",
            "id": "req-1",
            "method": "test.echo",
            "params": {},
        }, separators=(",", ":")).encode("utf-8")
        length = struct.pack(">I", len(data))
        self.sock2.sendall(length + data)

        response = self._recv_frame(self.sock2)
        self.assertFalse(response.ok)
        self.assertEqual(response.error["code"], "CONTROL_PROTOCOL_ERROR")

        control.shutdown()
        thread.join(timeout=1)

    def test_runtime_ready_event_sent_on_start(self):
        paths = Mock(spec=SumirePaths)
        paths.root = Path("/tmp/test")
        control = ControlProtocol(self.sock1.fileno(), paths, "test-build")

        thread = threading.Thread(target=control.run, daemon=True)
        thread.start()

        time.sleep(0.1)

        ready = self._recv_frame(self.sock2)
        self.assertEqual(ready.kind, "event")
        self.assertEqual(ready.event, "runtime.ready")
        self.assertIsNotNone(ready.worker_epoch)
        self.assertEqual(ready.build, "test-build")

        control.shutdown()
        thread.join(timeout=1)

    def test_create_error_response(self):
        error = create_error_response("TEST_ERROR", "test_key", {"param": "value"})
        self.assertEqual(error["code"], "TEST_ERROR")
        self.assertEqual(error["message_key"], "test_key")
        self.assertEqual(error["params"], {"param": "value"})


if __name__ == "__main__":
    unittest.main()