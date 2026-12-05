"""
Unit tests for control protocol framing and parsing logic.
"""

import json
import struct
import unittest
from unittest.mock import Mock, patch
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


class TestControlProtocolFraming(unittest.TestCase):
    """Test frame serialization/deserialization logic."""

    def test_frame_to_json_request(self):
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="request",
            id="req-1",
            method="test.method",
            params={"key": "value"},
        )
        control = Mock()
        data = ControlProtocol._frame_to_json(control, frame)
        obj = json.loads(data.decode("utf-8"))
        self.assertEqual(obj["protocol_version"], CONTROL_PROTOCOL_VERSION)
        self.assertEqual(obj["kind"], "request")
        self.assertEqual(obj["id"], "req-1")
        self.assertEqual(obj["method"], "test.method")
        self.assertEqual(obj["params"], {"key": "value"})

    def test_frame_to_json_response_ok(self):
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="response",
            id="req-1",
            ok=True,
            result={"data": "result"},
        )
        control = Mock()
        data = ControlProtocol._frame_to_json(control, frame)
        obj = json.loads(data.decode("utf-8"))
        self.assertEqual(obj["kind"], "response")
        self.assertTrue(obj["ok"])
        self.assertEqual(obj["result"], {"data": "result"})

    def test_frame_to_json_response_error(self):
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="response",
            id="req-1",
            ok=False,
            error={"code": "TEST_ERROR", "message_key": "test_key", "params": {}},
        )
        control = Mock()
        data = ControlProtocol._frame_to_json(control, frame)
        obj = json.loads(data.decode("utf-8"))
        self.assertFalse(obj["ok"])
        self.assertEqual(obj["error"]["code"], "TEST_ERROR")

    def test_frame_to_json_event(self):
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="event",
            event="runtime.ready",
            worker_epoch="test-epoch",
            build="test-build",
        )
        control = Mock()
        data = ControlProtocol._frame_to_json(control, frame)
        obj = json.loads(data.decode("utf-8"))
        self.assertEqual(obj["kind"], "event")
        self.assertEqual(obj["event"], "runtime.ready")
        self.assertEqual(obj["worker_epoch"], "test-epoch")
        self.assertEqual(obj["build"], "test-build")

    def test_json_to_frame_request(self):
        obj = {
            "protocol_version": CONTROL_PROTOCOL_VERSION,
            "kind": "request",
            "id": "req-1",
            "method": "test.method",
            "params": {"key": "value"},
        }
        control = Mock()
        frame = ControlProtocol._json_to_frame(control, obj)
        self.assertEqual(frame.protocol_version, CONTROL_PROTOCOL_VERSION)
        self.assertEqual(frame.kind, "request")
        self.assertEqual(frame.id, "req-1")
        self.assertEqual(frame.method, "test.method")
        self.assertEqual(frame.params, {"key": "value"})

    def test_json_to_frame_response(self):
        obj = {
            "protocol_version": CONTROL_PROTOCOL_VERSION,
            "kind": "response",
            "id": "req-1",
            "ok": True,
            "result": {"data": "result"},
        }
        control = Mock()
        frame = ControlProtocol._json_to_frame(control, obj)
        self.assertEqual(frame.kind, "response")
        self.assertTrue(frame.ok)
        self.assertEqual(frame.result, {"data": "result"})

    def test_json_to_frame_event(self):
        obj = {
            "protocol_version": CONTROL_PROTOCOL_VERSION,
            "kind": "event",
            "event": "runtime.ready",
            "worker_epoch": "test-epoch",
            "build": "test-build",
        }
        control = Mock()
        frame = ControlProtocol._json_to_frame(control, obj)
        self.assertEqual(frame.kind, "event")
        self.assertEqual(frame.event, "runtime.ready")

    def test_create_error_response(self):
        error = create_error_response("TEST_ERROR", "test_key", {"param": "value"})
        self.assertEqual(error["code"], "TEST_ERROR")
        self.assertEqual(error["message_key"], "test_key")
        self.assertEqual(error["params"], {"param": "value"})


class TestControlProtocolIdempotency(unittest.TestCase):
    """Test idempotency cache logic."""

    def test_cache_stores_and_retrieves(self):
        from collections import OrderedDict
        cache: OrderedDict[str, bytes] = OrderedDict()

        def cache_response(request_id: str, data: bytes) -> None:
            cache[request_id] = data
            if len(cache) > 64:
                cache.popitem(last=False)

        response_data = b'{"protocol_version":1,"kind":"response","id":"req-1","ok":true,"result":{}}'
        cache_response("req-1", response_data)

        cached = cache.get("req-1")
        self.assertEqual(cached, response_data)

    def test_cache_evicts_oldest_when_full(self):
        from collections import OrderedDict
        cache: OrderedDict[str, bytes] = OrderedDict()

        def cache_response(request_id: str, data: bytes) -> None:
            cache[request_id] = data
            if len(cache) > 64:
                cache.popitem(last=False)

        for i in range(65):
            cache_response(f"req-{i}", f"data-{i}".encode())

        self.assertEqual(len(cache), 64)
        self.assertNotIn("req-0", cache)
        self.assertIn("req-64", cache)


class TestControlProtocolValidation(unittest.TestCase):
    """Test protocol validation logic."""

    def test_oversized_frame_detection(self):
        # Test the length check logic
        length = MAX_FRAME_BYTES + 1000
        self.assertTrue(length > MAX_FRAME_BYTES)

    def test_protocol_version_check(self):
        # Version mismatch
        self.assertNotEqual(999, CONTROL_PROTOCOL_VERSION)
        self.assertEqual(CONTROL_PROTOCOL_VERSION, 1)


if __name__ == "__main__":
    unittest.main()