"""
Minimal inference API server for Sumire runtime.

Only the 6 routes from contracts/api-routes.json are exposed:
- GET /health
- GET /v1/models
- POST /v1/chat/completions
- POST /v1/completions
- POST /v1/messages
- POST /v1/responses

All other routes return 404.
"""

import asyncio
import hashlib
import hmac
import os
import json
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional, AsyncGenerator
from dataclasses import dataclass, field
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, Response, HTTPException, Depends, status
from fastapi.responses import JSONResponse, StreamingResponse
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from pydantic import BaseModel, Field
import uvicorn

from .config_adapter import ConfigAdapter, RuntimeConfig
from .paths import SumirePaths
from .observability import setup_observability, BoundedQueue

security = HTTPBearer(auto_error=False)


@dataclass
class AdmissionState:
    active_requests: int = 0
    waiting_requests: int = 0
    waiting_payload_bytes: int = 0
    waiting_input_tokens: int = 0
    queue: List[Dict[str, Any]] = field(default_factory=list)
    lock: threading.Lock = field(default_factory=threading.Lock)


class AdmissionController:
    def __init__(self, config: RuntimeConfig):
        self.max_active = config.admission_max_active_requests
        self.max_waiting = config.admission_max_waiting_requests
        self.max_waiting_payload_bytes = config.admission_max_waiting_payload_bytes
        self.max_waiting_input_tokens = config.admission_max_waiting_input_tokens
        self.queue_timeout = config.admission_queue_timeout_seconds
        self.state = AdmissionState()

    async def acquire(self, request: Request, estimated_tokens: int = 0, payload_bytes: int = 0) -> None:
        async def check_admission() -> bool:
            with self.state.lock:
                if self.state.active_requests >= self.max_active:
                    if self.state.waiting_requests >= self.max_waiting:
                        return False
                    if self.state.waiting_payload_bytes + payload_bytes > self.max_waiting_payload_bytes:
                        return False
                    if self.state.waiting_input_tokens + estimated_tokens > self.max_waiting_input_tokens:
                        return False
                    return True
                return True

        if not await check_admission():
            raise HTTPException(
                status_code=503,
                detail="Queue full",
                headers={"Retry-After": "5"},
            )

        with self.state.lock:
            if self.state.active_requests >= self.max_active:
                self.state.waiting_requests += 1
                self.state.waiting_payload_bytes += payload_bytes
                self.state.waiting_input_tokens += estimated_tokens
                event = threading.Event()
                self.state.queue.append({"event": event, "start": time.time()})
            else:
                self.state.active_requests += 1
                return

        try:
            await asyncio.get_event_loop().run_in_executor(None, event.wait, self.queue_timeout)
        except Exception:
            with self.state.lock:
                self.state.waiting_requests -= 1
                self.state.waiting_payload_bytes -= payload_bytes
                self.state.waiting_input_tokens -= estimated_tokens
            raise HTTPException(
                status_code=503,
                detail="Queue timeout",
                headers={"Retry-After": "5"},
            )

        with self.state.lock:
            self.state.waiting_requests -= 1
            self.state.waiting_payload_bytes -= payload_bytes
            self.state.waiting_input_tokens -= estimated_tokens
            self.state.active_requests += 1

    def release(self) -> None:
        with self.state.lock:
            self.state.active_requests = max(0, self.state.active_requests - 1)
            if self.state.queue and self.state.active_requests < self.max_active:
                next_item = self.state.queue.pop(0)
                self.state.active_requests += 1
                next_item["event"].set()


class APIKeyAuth:
    def __init__(self, key_path: Optional[str], key_digest: Optional[str] = None):
        self.digest: Optional[bytes] = None
        if key_digest is not None:
            try:
                digest = bytes.fromhex(key_digest)
                if len(digest) == hashlib.sha256().digest_size:
                    self.digest = digest
            except ValueError:
                pass
        elif key_path:
            try:
                key = Path(key_path).read_text(encoding="utf-8").strip()
                if key:
                    self.digest = hashlib.sha256(key.encode("utf-8")).digest()
            except (OSError, UnicodeError):
                pass

    async def __call__(
        self,
        request: Request,
        credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
    ) -> bool:
        if self.digest is None:
            raise HTTPException(status_code=401, detail="API key unavailable")

        api_key_value = None
        if credentials is not None:
            api_key_value = credentials.credentials
        else:
            api_key_value = request.headers.get("x-api-key")

        if api_key_value is None:
            raise HTTPException(status_code=401, detail="API key required")

        if not hmac.compare_digest(hashlib.sha256(api_key_value.encode("utf-8")).digest(), self.digest):
            raise HTTPException(status_code=401, detail="Invalid API key")

        return True


class StubEngine:
    def __init__(self, variant: str = "oq4e"):
        self.variant = variant
        self.loaded = True

    async def chat_completions(
        self,
        messages: List[Dict[str, str]],
        stream: bool = False,
        max_tokens: int = 4096,
        temperature: float = 0.7,
        **kwargs,
    ) -> Dict[str, Any] | AsyncGenerator[str, None]:
        content = "This is a stub response from the Sumire runtime."
        if stream:
            async def generator():
                chunk = {
                    "id": f"chatcmpl-{uuid.uuid4().hex[:8]}",
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": self.variant,
                    "choices": [{"index": 0, "delta": {"content": content}, "finish_reason": None}],
                }
                yield f"data: {json.dumps(chunk)}\n\n"
                await asyncio.sleep(0)
                final_chunk = {
                    "id": f"chatcmpl-{uuid.uuid4().hex[:8]}",
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": self.variant,
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                }
                yield f"data: {json.dumps(final_chunk)}\n\n"
                yield "data: [DONE]\n\n"
            return generator()
        else:
            return {
                "id": f"chatcmpl-{uuid.uuid4().hex[:8]}",
                "object": "chat.completion",
                "created": int(time.time()),
                "model": self.variant,
                "choices": [
                    {
                        "index": 0,
                        "message": {"role": "assistant", "content": content},
                        "finish_reason": "stop",
                    }
                ],
                "usage": {
                    "prompt_tokens": sum(len(m.get("content", "")) for m in messages) // 4,
                    "completion_tokens": len(content) // 4,
                    "total_tokens": (sum(len(m.get("content", "")) for m in messages) + len(content)) // 4,
                },
            }

    async def completions(
        self,
        prompt: str,
        stream: bool = False,
        max_tokens: int = 4096,
        temperature: float = 0.7,
        **kwargs,
    ) -> Dict[str, Any] | AsyncGenerator[str, None]:
        content = "This is a stub completion from the Sumire runtime."
        if stream:
            async def generator():
                chunk = {
                    "id": f"cmpl-{uuid.uuid4().hex[:8]}",
                    "object": "text_completion.chunk",
                    "created": int(time.time()),
                    "model": self.variant,
                    "choices": [{"index": 0, "text": content, "finish_reason": None}],
                }
                yield f"data: {json.dumps(chunk)}\n\n"
                await asyncio.sleep(0)
                final_chunk = {
                    "id": f"cmpl-{uuid.uuid4().hex[:8]}",
                    "object": "text_completion.chunk",
                    "created": int(time.time()),
                    "model": self.variant,
                    "choices": [{"index": 0, "text": "", "finish_reason": "stop"}],
                }
                yield f"data: {json.dumps(final_chunk)}\n\n"
                yield "data: [DONE]\n\n"
            return generator()
        else:
            return {
                "id": f"cmpl-{uuid.uuid4().hex[:8]}",
                "object": "text_completion",
                "created": int(time.time()),
                "model": self.variant,
                "choices": [
                    {
                        "index": 0,
                        "text": content,
                        "finish_reason": "stop",
                    }
                ],
                "usage": {
                    "prompt_tokens": len(prompt) // 4,
                    "completion_tokens": len(content) // 4,
                    "total_tokens": (len(prompt) + len(content)) // 4,
                },
            }

    async def messages(
        self,
        messages: List[Dict[str, str]],
        stream: bool = False,
        max_tokens: int = 4096,
        temperature: float = 0.7,
        **kwargs,
    ) -> Dict[str, Any] | AsyncGenerator[str, None]:
        return await self.chat_completions(messages, stream, max_tokens, temperature, **kwargs)

    async def responses(
        self,
        input: str,
        stream: bool = False,
        max_tokens: int = 4096,
        temperature: float = 0.7,
        **kwargs,
    ) -> Dict[str, Any] | AsyncGenerator[str, None]:
        content = "This is a stub response from the Sumire runtime."
        if stream:
            async def generator():
                chunk = {
                    "id": f"resp-{uuid.uuid4().hex[:8]}",
                    "object": "response.chunk",
                    "created": int(time.time()),
                    "model": self.variant,
                    "output": [{"type": "text", "text": content}],
                }
                yield f"data: {json.dumps(chunk)}\n\n"
                await asyncio.sleep(0)
                yield "data: [DONE]\n\n"
            return generator()
        else:
            return {
                "id": f"resp-{uuid.uuid4().hex[:8]}",
                "object": "response",
                "created": int(time.time()),
                "model": self.variant,
                "output": [{"type": "text", "text": content}],
                "usage": {
                    "input_tokens": len(input) // 4,
                    "output_tokens": len(content) // 4,
                    "total_tokens": (len(input) + len(content)) // 4,
                },
            }


def create_app(config: RuntimeConfig, paths: SumirePaths) -> FastAPI:
    stub_mode = os.environ.get("SUMIRE_DEV_STUB_ENGINE", "0") == "1"
    api_key_path = os.environ.get("SUMIRE_API_KEY_PATH")

    auth = APIKeyAuth(api_key_path, os.environ.get("SUMIRE_API_KEY_SHA256"))
    if config.api_bind != "127.0.0.1" and auth.digest is None:
        raise ValueError("An API key is required for non-loopback binding")
    admission = AdmissionController(config)
    engine = StubEngine() if stub_mode else None

    bounded_queue = BoundedQueue(max_items=config.logging_bounded_queue_size, max_bytes=config.logging_bounded_queue_bytes)
    setup_observability(bounded_queue)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        yield

    app = FastAPI(
        title="Sumire API",
        version="0.1.0",
        lifespan=lifespan,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
    )

    @app.middleware("http")
    async def block_unknown_routes(request: Request, call_next):
        allowed_paths = {
            "/health",
            "/v1/models",
            "/v1/chat/completions",
            "/v1/completions",
            "/v1/messages",
            "/v1/responses",
        }
        if request.url.path not in allowed_paths:
            return JSONResponse(status_code=404, content={"detail": "Not found"})
        return await call_next(request)

    @app.get("/health")
    async def health():
        return {"status": "ok"}

    @app.get("/v1/models")
    async def list_models(_: bool = Depends(auth)):
        if stub_mode:
            return {
                "object": "list",
                "data": [
                    {
                        "id": "oq4e",
                        "object": "model",
                        "created": int(time.time()),
                        "owned_by": "sumire",
                    }
                ],
            }
        raise HTTPException(status_code=503, detail="Engine not loaded")

    def estimate_tokens(text: str) -> int:
        return len(text) // 4

    async def admit_request(request: Request, body: dict) -> None:
        payload_bytes = len(json.dumps(body).encode("utf-8"))
        estimated_tokens = 0
        if "messages" in body:
            for m in body["messages"]:
                estimated_tokens += estimate_tokens(m.get("content", ""))
        elif "prompt" in body:
            if isinstance(body["prompt"], str):
                estimated_tokens += estimate_tokens(body["prompt"])
            elif isinstance(body["prompt"], list):
                for p in body["prompt"]:
                    estimated_tokens += estimate_tokens(str(p))
        elif "input" in body:
            estimated_tokens += estimate_tokens(str(body["input"]))
        await admission.acquire(request, estimated_tokens, payload_bytes)

    @app.post("/v1/chat/completions")
    async def chat_completions(request: Request, _: bool = Depends(auth)):
        body = await request.json()
        await admit_request(request, body)
        try:
            if engine is None:
                raise HTTPException(status_code=503, detail="Engine not loaded")

            stream = body.get("stream", False)
            result = await engine.chat_completions(
                messages=body.get("messages", []),
                stream=stream,
                max_tokens=body.get("max_tokens", 4096),
                temperature=body.get("temperature", 0.7),
            )

            if stream:
                return StreamingResponse(result, media_type="text/event-stream")
            return JSONResponse(content=result)
        finally:
            admission.release()

    @app.post("/v1/completions")
    async def completions(request: Request, _: bool = Depends(auth)):
        body = await request.json()
        await admit_request(request, body)
        try:
            if engine is None:
                raise HTTPException(status_code=503, detail="Engine not loaded")

            stream = body.get("stream", False)
            result = await engine.completions(
                prompt=body.get("prompt", ""),
                stream=stream,
                max_tokens=body.get("max_tokens", 4096),
                temperature=body.get("temperature", 0.7),
            )

            if stream:
                return StreamingResponse(result, media_type="text/event-stream")
            return JSONResponse(content=result)
        finally:
            admission.release()

    @app.post("/v1/messages")
    async def messages(request: Request, _: bool = Depends(auth)):
        body = await request.json()
        await admit_request(request, body)
        try:
            if engine is None:
                raise HTTPException(status_code=503, detail="Engine not loaded")

            stream = body.get("stream", False)
            result = await engine.messages(
                messages=body.get("messages", []),
                stream=stream,
                max_tokens=body.get("max_tokens", 4096),
                temperature=body.get("temperature", 0.7),
            )

            if stream:
                return StreamingResponse(result, media_type="text/event-stream")
            return JSONResponse(content=result)
        finally:
            admission.release()

    @app.post("/v1/responses")
    async def responses(request: Request, _: bool = Depends(auth)):
        body = await request.json()
        await admit_request(request, body)
        try:
            if engine is None:
                raise HTTPException(status_code=503, detail="Engine not loaded")

            store = body.get("store", False)
            if store:
                raise HTTPException(status_code=400, detail="RESPONSES_STATELESS_ONLY")

            previous_response_id = body.get("previous_response_id")
            if previous_response_id:
                raise HTTPException(status_code=400, detail="RESPONSES_STATELESS_ONLY")

            stream = body.get("stream", False)
            result = await engine.responses(
                input=body.get("input", ""),
                stream=stream,
                max_tokens=body.get("max_tokens", 4096),
                temperature=body.get("temperature", 0.7),
            )

            if stream:
                return StreamingResponse(result, media_type="text/event-stream")
            return JSONResponse(content=result)
        finally:
            admission.release()

    return app


class _ReadyServer(uvicorn.Server):
    def __init__(self, config: uvicorn.Config, ready: threading.Event):
        super().__init__(config)
        self.ready = ready

    async def startup(self, sockets=None):
        await super().startup(sockets=sockets)
        self.ready.set()


class ServerManager:
    def __init__(self, config: RuntimeConfig, paths: SumirePaths):
        self.config = config
        self.paths = paths
        self.app = create_app(config, paths)
        self.server: Optional[uvicorn.Server] = None
        self.thread: Optional[threading.Thread] = None
        self._started = threading.Event()

    def start(self) -> None:
        config = uvicorn.Config(
            self.app,
            host=self.config.api_bind,
            port=self.config.api_port,
            log_config=None,
            access_log=False,
            workers=1,
            proxy_headers=False,
            timeout_graceful_shutdown=3,
        )
        self.server = _ReadyServer(config, self._started)
        self.thread = threading.Thread(target=self._run_server, daemon=True)
        self.thread.start()
        if not self._started.wait(timeout=10) or not self.server.started:
            self.stop()
            raise RuntimeError("Inference listener failed to start")

    def _run_server(self) -> None:
        assert self.server is not None
        try:
            self.server.run()
        except SystemExit:
            # Uvicorn reports a failed bind via SystemExit in this thread.
            pass
        finally:
            self._started.set()

    def stop(self) -> None:
        if self.server:
            self.server.should_exit = True
        if self.thread:
            self.thread.join(timeout=5)
