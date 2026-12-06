"""
IPC control protocol implementation for Sumire runtime.
"""

import os
import json
import struct
import uuid
import socket
import threading
from typing import Optional, Dict, Any, Callable, Awaitable
from dataclasses import dataclass, field
from collections import OrderedDict

from .paths import SumirePaths, BootstrapError

CONTROL_PROTOCOL_VERSION = 1
MAX_FRAME_BYTES = 256 * 1024
IDEMPOTENCY_CACHE_SIZE = 64


@dataclass
class IpcFrame:
    protocol_version: int
    kind: str
    id: Optional[str] = None
    method: Optional[str] = None
    params: Optional[Dict[str, Any]] = None
    ok: Optional[bool] = None
    result: Optional[Dict[str, Any]] = None
    error: Optional[Dict[str, Any]] = None
    event: Optional[str] = None
    worker_epoch: Optional[str] = None
    build: Optional[str] = None
    operation_id: Optional[str] = None
    phase: Optional[str] = None
    progress: Optional[Dict[str, Any]] = None
    variant: Optional[str] = None


class ControlProtocol:
    def __init__(self, ipc_fd: int, paths: SumirePaths, build_info: str):
        self._fd = ipc_fd
        self._paths = paths
        self._build_info = build_info
        self._worker_epoch = str(uuid.uuid4())
        self._socket = socket.socket(fileno=ipc_fd)
        self._socket.setblocking(True)
        self._lock = threading.Lock()
        self._idempotency_cache: OrderedDict[str, bytes] = OrderedDict()
        self._handlers: Dict[str, Callable[[Dict[str, Any]], Dict[str, Any]]] = {}
        self._running = False

    def register_handler(self, method: str, handler: Callable[[Dict[str, Any]], Dict[str, Any]]) -> None:
        self._handlers[method] = handler

    def send_ready(self) -> None:
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="event",
            event="runtime.ready",
            worker_epoch=self._worker_epoch,
            build=self._build_info,
        )
        self._send_frame(frame)

    def _send_frame(self, frame: IpcFrame) -> None:
        data = self._frame_to_json(frame)
        if len(data) > MAX_FRAME_BYTES:
            raise ValueError(f"Frame exceeds maximum size: {len(data)} > {MAX_FRAME_BYTES}")
        length = struct.pack(">I", len(data))
        with self._lock:
            self._socket.sendall(length + data)

    def _frame_to_json(self, frame: IpcFrame) -> bytes:
        obj = {
            "protocol_version": frame.protocol_version,
            "kind": frame.kind,
        }
        if frame.id is not None:
            obj["id"] = frame.id
        if frame.method is not None:
            obj["method"] = frame.method
        if frame.params is not None:
            obj["params"] = frame.params
        if frame.ok is not None:
            obj["ok"] = frame.ok
        if frame.result is not None:
            obj["result"] = frame.result
        if frame.error is not None:
            obj["error"] = frame.error
        if frame.event is not None:
            obj["event"] = frame.event
        if frame.worker_epoch is not None:
            obj["worker_epoch"] = frame.worker_epoch
        if frame.build is not None:
            obj["build"] = frame.build
        if frame.operation_id is not None:
            obj["operation_id"] = frame.operation_id
        if frame.phase is not None:
            obj["phase"] = frame.phase
        if frame.progress is not None:
            obj["progress"] = frame.progress
        if frame.variant is not None:
            obj["variant"] = frame.variant
        return json.dumps(obj, separators=(",", ":")).encode("utf-8")

    def _recv_frame(self) -> Optional[IpcFrame]:
        length_bytes = self._recv_exact(4)
        if length_bytes is None:
            return None
        length = struct.unpack(">I", length_bytes)[0]
        if length > MAX_FRAME_BYTES:
            self._send_error_response(None, "CONTROL_PROTOCOL_ERROR", "frame_too_large", {"max": MAX_FRAME_BYTES, "got": length})
            return None
        data = self._recv_exact(length)
        if data is None:
            return None
        try:
            obj = json.loads(data.decode("utf-8"))
        except json.JSONDecodeError:
            self._send_error_response(None, "CONTROL_PROTOCOL_ERROR", "invalid_json", {})
            return None
        if obj.get("protocol_version") != CONTROL_PROTOCOL_VERSION:
            self._send_error_response(obj.get("id"), "CONTROL_PROTOCOL_ERROR", "unknown_protocol_version", {"expected": CONTROL_PROTOCOL_VERSION})
            return None
        return self._json_to_frame(obj)

    def _recv_exact(self, n: int) -> Optional[bytes]:
        buf = bytearray()
        while len(buf) < n:
            chunk = self._socket.recv(n - len(buf))
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf)

    def _json_to_frame(self, obj: Dict[str, Any]) -> IpcFrame:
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

    def _send_response(self, request_id: str, ok: bool, result: Optional[Dict[str, Any]] = None, error: Optional[Dict[str, Any]] = None) -> None:
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="response",
            id=request_id,
            ok=ok,
            result=result,
            error=error,
        )
        self._send_frame(frame)

    def _send_error_response(self, request_id: Optional[str], code: str, message_key: str, params: Dict[str, Any]) -> None:
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="response",
            id=request_id or "",
            ok=False,
            error={"code": code, "message_key": message_key, "params": params},
        )
        self._send_frame(frame)

    def _send_event(self, event: str, **kwargs) -> None:
        frame = IpcFrame(
            protocol_version=CONTROL_PROTOCOL_VERSION,
            kind="event",
            event=event,
            **kwargs,
        )
        self._send_frame(frame)

    def send_progress(self, operation_id: str, phase: str, progress: Dict[str, Any]) -> None:
        self._send_event("operation.progress", operation_id=operation_id, phase=phase, progress=progress)

    def run(self) -> None:
        self._running = True
        self.send_ready()
        while self._running:
            frame = self._recv_frame()
            if frame is None:
                break
            self._handle_frame(frame)

    def _handle_frame(self, frame: IpcFrame) -> None:
        if frame.kind == "request":
            self._handle_request(frame)
        elif frame.kind == "response":
            pass
        elif frame.kind == "event":
            pass

    def _handle_request(self, frame: IpcFrame) -> None:
        request_id = frame.id
        if request_id is None:
            self._send_error_response(None, "CONTROL_PROTOCOL_ERROR", "missing_request_id", {})
            return

        cached = self._idempotency_cache.get(request_id)
        if cached is not None:
            with self._lock:
                self._socket.sendall(struct.pack(">I", len(cached)) + cached)
            return

        method = frame.method
        if method is None:
            self._send_error_response(request_id, "CONTROL_PROTOCOL_ERROR", "missing_method", {})
            return

        handler = self._handlers.get(method)
        if handler is None:
            self._send_error_response(request_id, "NOT_IMPLEMENTED", "method_not_implemented", {"method": method})
            return

        try:
            params = frame.params or {}
            result = handler(params)
            if isinstance(result, dict) and "error" in result:
                error = result["error"]
                self._send_error_response(request_id, error.get("code", "INTERNAL_ERROR"), error.get("message_key", "handler_error"), error.get("params", {}))
            else:
                self._send_response(request_id, True, result=result)
                response_data = self._frame_to_json(IpcFrame(
                    protocol_version=CONTROL_PROTOCOL_VERSION,
                    kind="response",
                    id=request_id,
                    ok=True,
                    result=result,
                ))
                self._cache_response(request_id, response_data)
        except Exception as e:
            self._send_error_response(request_id, "INTERNAL_ERROR", "handler_exception", {"error": str(e)})

    def _cache_response(self, request_id: str, data: bytes) -> None:
        self._idempotency_cache[request_id] = data
        if len(self._idempotency_cache) > IDEMPOTENCY_CACHE_SIZE:
            self._idempotency_cache.popitem(last=False)

    def shutdown(self) -> None:
        self._running = False
        # Do not close the socket - it is owned by the native side (parent process).
        # The native side will close its end of the socketpair.


def create_error_response(code: str, message_key: str, params: Dict[str, Any]) -> Dict[str, Any]:
    return {"code": code, "message_key": message_key, "params": params}