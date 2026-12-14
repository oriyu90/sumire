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
from typing import Any, Callable, Dict, List, Optional, AsyncGenerator
from dataclasses import dataclass, field
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, Response, HTTPException, Depends, status
from fastapi.responses import JSONResponse, StreamingResponse
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from pydantic import BaseModel, Field
import uvicorn

from .chat_media import ContentDecoder, MAX_VISION_TOKENS, Media, MediaInputError
from .chat_tools import ChatPrompt, ToolCall
from .config_adapter import ConfigAdapter, RuntimeConfig
from .paths import SumirePaths
from .engine import ContextLimitExceeded, EngineManager, EngineUnavailable, TextStart, TextEnd
from .text_api import TextWire, prompt_for
from .observability import setup_observability, BoundedQueue

security = HTTPBearer(auto_error=False)


@dataclass
class AdmissionState:
    active_requests: int = 0
    waiting_requests: int = 0
    waiting_payload_bytes: int = 0
    waiting_input_tokens: int = 0
    queue: list[asyncio.Future[None]] = field(default_factory=list)


class AdmissionController:
    def __init__(self, config: RuntimeConfig, max_active_requests: Optional[Callable[[], int]] = None):
        self._max_active_source = max_active_requests or (lambda: config.admission_max_active_requests)
        self.max_waiting = config.admission_max_waiting_requests
        self.max_waiting_payload_bytes = config.admission_max_waiting_payload_bytes
        self.max_waiting_input_tokens = config.admission_max_waiting_input_tokens
        self.queue_timeout = config.admission_queue_timeout_seconds
        self.state = AdmissionState()

    @property
    def max_active(self) -> int:
        return self._max_active_source()

    async def acquire(self, request: Request, estimated_tokens: int = 0, payload_bytes: int = 0) -> None:
        # All state transitions run on the single ASGI event loop.
        state = self.state
        self._dispatch()
        if not state.queue and state.active_requests < self.max_active:
            state.active_requests += 1
            return
        if (
            state.waiting_requests >= self.max_waiting
            or state.waiting_payload_bytes + payload_bytes > self.max_waiting_payload_bytes
            or state.waiting_input_tokens + estimated_tokens > self.max_waiting_input_tokens
        ):
            raise HTTPException(status_code=503, detail="Queue full", headers={"Retry-After": "5"})
        waiter = asyncio.get_running_loop().create_future()
        state.queue.append(waiter)
        state.waiting_requests += 1
        state.waiting_payload_bytes += payload_bytes
        state.waiting_input_tokens += estimated_tokens
        acquired = False
        loop = asyncio.get_running_loop()
        deadline = loop.time() + self.queue_timeout
        try:
            while True:
                remaining = max(0, deadline - loop.time())
                await asyncio.wait((waiter,), timeout=min(0.25, remaining))
                if request is not None and await request.is_disconnected():
                    raise HTTPException(status_code=499, detail="Client disconnected")
                if waiter.done():
                    acquired = True
                    break
                if loop.time() >= deadline:
                    raise HTTPException(status_code=503, detail="Queue timeout", headers={"Retry-After": "5"})
        finally:
            if waiter in state.queue:
                state.queue.remove(waiter)
                waiter.cancel()
            elif not acquired:
                self.release()
            state.waiting_requests -= 1
            state.waiting_payload_bytes -= payload_bytes
            state.waiting_input_tokens -= estimated_tokens

    def _dispatch(self) -> None:
        state = self.state
        while state.queue and state.active_requests < self.max_active:
            state.active_requests += 1
            state.queue.pop(0).set_result(None)

    def release(self) -> None:
        self.state.active_requests -= 1
        self._dispatch()


class _ManagedStreamingResponse(StreamingResponse):
    def __init__(self, contents, release, **kwargs):
        super().__init__(contents, **kwargs)
        self.release = release

    async def __call__(self, scope, receive, send):
        try:
            await super().__call__(scope, receive, send)
        finally:
            # Also runs if the client disappears before the body is started.
            await self.release()


async def _wait_for_client_disconnect(request: Request) -> None:
    # Own ASGI receive only after read_body and before the streaming response
    # takes over. An awaited receive preserves the disconnect notification
    # through middleware, unlike polling an already-cancelled receive scope.
    while (await request.receive())["type"] != "http.disconnect":
        pass


async def _while_client_connected(request: Request, operation):
    work = asyncio.ensure_future(operation)
    watch = asyncio.create_task(_wait_for_client_disconnect(request))
    try:
        done, _ = await asyncio.wait((work, watch), return_when=asyncio.FIRST_COMPLETED)
        if watch in done:
            watch.result()
            raise HTTPException(status_code=499, detail="Client disconnected")
        return work.result()
    finally:
        # Also on ASGI task cancellation: stop the current anext before the
        # handler calls aclose, and never leave a second ASGI receive pending.
        for task in (work, watch):
            if not task.done():
                task.cancel()
        await asyncio.gather(work, watch, return_exceptions=True)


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


def create_app(config: RuntimeConfig, paths: SumirePaths, manager: EngineManager | None = None) -> FastAPI:
    stub_mode = os.environ.get("SUMIRE_DEV_STUB_ENGINE", "0") == "1"
    api_key_path = os.environ.get("SUMIRE_API_KEY_PATH")

    auth = APIKeyAuth(api_key_path, os.environ.get("SUMIRE_API_KEY_SHA256"))
    if config.api_bind != "127.0.0.1" and auth.digest is None:
        raise ValueError("An API key is required for non-loopback binding")
    admission = AdmissionController(
        config,
        max_active_requests=lambda: manager.max_active_requests
        if manager is not None and not stub_mode else config.admission_max_active_requests,
    )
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
        state = manager.get_status() if manager else {}
        data = []
        if state.get("loaded"):
            data.append({
                "id": state["variant"], "object": "model", "owned_by": "sumire",
                "context_window": state["effective_context_limit"],
                "model_context_window": state["model_context_limit"],
            })
        elif state.get("idle_released") and state.get("idle_variant"):
            # Idle residency keeps the model ID listed while the weights are released.
            data.append({
                "id": state["idle_variant"], "object": "model", "owned_by": "sumire",
                "context_window": state.get("effective_context_limit"),
                "model_context_window": state.get("idle_model_context_limit"),
            })
        return {"object": "list", "data": data}

    def current_config() -> RuntimeConfig:
        return manager.runtime_config if manager is not None and not stub_mode else config

    async def read_body(request: Request) -> dict:
        limit = current_config().admission_max_waiting_payload_bytes
        body = bytearray()
        async for chunk in request.stream():
            if len(body) + len(chunk) > limit:
                raise HTTPException(status_code=413, detail="Request body too large")
            body.extend(chunk)
        try:
            data = json.loads(body)
        except (ValueError, UnicodeError, RecursionError):
            raise HTTPException(status_code=400, detail="Invalid JSON") from None
        if not isinstance(data, dict):
            raise HTTPException(status_code=400, detail="Expected JSON object")
        request.state.sumire_payload_size = len(body)
        return data

    def estimate_tokens(text: str) -> int:
        return len(text) // 4

    async def admit_request(request: Request, body: dict, *, prompt=None) -> None:
        payload_bytes = request.state.sumire_payload_size
        estimated_tokens = 0
        if isinstance(prompt, str):
            estimated_tokens = len(prompt.encode("utf-8", errors="replace"))
        elif isinstance(prompt, ChatPrompt):
            # The bounded request body includes schemas, call arguments and
            # results. Charge these too, plus the template's fixed overhead.
            uploads = [part for turn in prompt.messages if isinstance(turn["content"], tuple)
                       for part in turn["content"] if isinstance(part, Media)]
            media_bytes = sum(len(part.encoded) for part in uploads)
            estimated_tokens = payload_bytes - media_bytes + (MAX_VISION_TOKENS if uploads else 0) + 128 + 16 * len(prompt.messages)
        elif isinstance(prompt, list):
            estimated_tokens = 16 + sum(16 + len(turn["content"].encode("utf-8", errors="replace")) for turn in prompt)
        elif "messages" in body:
            estimated_tokens += estimate_tokens(str(body["messages"]))
        elif "prompt" in body:
            if isinstance(body["prompt"], str):
                estimated_tokens += estimate_tokens(body["prompt"])
            elif isinstance(body["prompt"], list):
                for p in body["prompt"]:
                    estimated_tokens += estimate_tokens(str(p))
        elif "input" in body:
            estimated_tokens += estimate_tokens(str(body["input"]))
        active = current_config()
        if not stub_mode:
            admission.max_waiting = active.admission_max_waiting_requests
            admission.max_waiting_payload_bytes = active.admission_max_waiting_payload_bytes
            admission.max_waiting_input_tokens = active.admission_max_waiting_input_tokens
            admission.queue_timeout = active.admission_queue_timeout_seconds
        await admission.acquire(request, estimated_tokens, payload_bytes)

    async def real_text(kind: str, request: Request, body: dict):
        if manager is None:
            raise HTTPException(status_code=503, detail="Engine not loaded")
        state = manager.get_status()
        requested_model = body.get("model")
        if state.get("loaded"):
            variant = requested_model if requested_model is not None else state["variant"]
            if variant != state["variant"]:
                raise HTTPException(status_code=404, detail="Model not loaded")
        else:
            # Idle residency: the retained model ID stays routable while released.
            idle_variant = state.get("idle_variant")
            if idle_variant is None:
                raise HTTPException(status_code=503, detail="Engine not loaded")
            if requested_model is not None and requested_model != idle_variant:
                raise HTTPException(status_code=404, detail="Model not loaded")
            variant = idle_variant
        cfg = current_config()
        limit_field = "max_output_tokens" if kind == "responses" else "max_tokens"
        if kind == "chat" and "max_completion_tokens" in body:
            limit_field = "max_completion_tokens"
        # An explicit null/boolean must regress to the baseline integer-required
        # rule, so presence is tracked separately from the resolved value. The
        # engine resolves an omitted limit as min(configured cap, remaining
        # total frame) after tokenize.
        has_explicit_limit = limit_field in body
        max_tokens = body.get(limit_field)
        temperature = body.get("temperature", cfg.generation_temperature)
        top_p = body.get("top_p", cfg.generation_top_p)
        top_k = body.get("top_k", cfg.generation_top_k)
        repetition_penalty = body.get("repetition_penalty", cfg.generation_repetition_penalty)
        stream = body.get("stream", False)
        options = body.get("stream_options") or {}
        if type(stream) is not bool or not isinstance(options, dict):
            raise HTTPException(status_code=400, detail="Invalid streaming options")
        if has_explicit_limit:
            if type(max_tokens) is not int or max_tokens < 1:
                raise HTTPException(status_code=400, detail="Invalid output token limit")
            if max_tokens > cfg.generation_max_tokens:
                raise HTTPException(
                    status_code=400,
                    detail=f"Output limit {max_tokens} exceeds the configured maximum "
                           f"{cfg.generation_max_tokens}",
                )
        if type(temperature) not in (float, int) or not 0 <= temperature <= 2:
            raise HTTPException(status_code=400, detail="Invalid temperature")
        if type(top_p) not in (float, int) or not 0 <= top_p <= 1:
            raise HTTPException(status_code=400, detail="Invalid top_p")
        if type(top_k) is not int or not 0 <= top_k <= 100:
            raise HTTPException(status_code=400, detail="Invalid top_k")
        if type(repetition_penalty) not in (float, int) or not 0 <= repetition_penalty <= 2:
            raise HTTPException(status_code=400, detail="Invalid repetition_penalty")
        try:
            prompt = prompt_for(kind, body, parse_chat_content=ContentDecoder() if kind == "chat" else None)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from None

        await admit_request(request, body, prompt=prompt)
        manager.touch_activity()
        handed_off = False
        events = None

        async def release():
            try:
                if events is not None:
                    await events.aclose()
            finally:
                admission.release()

        try:
            # Admission may have waited; re-evaluate the engine state now so a
            # release, or another model's load during the queue, never leaks through.
            state = manager.get_status()
            if state.get("loaded"):
                if variant != state["variant"]:
                    raise HTTPException(status_code=404, detail="Model not loaded")
            else:
                idle_variant = state.get("idle_variant")
                if idle_variant is None:
                    raise HTTPException(status_code=503, detail="Engine not loaded")
                if variant != idle_variant:
                    raise HTTPException(status_code=404, detail="Model not loaded")
                # Idle-released: one shared reload serves every waiting request.
                result = manager.ensure_loaded()
                if "error" in result:
                    raise HTTPException(status_code=503, detail="Engine not available")
                if result.get("state") == "loading":
                    reloaded = await _while_client_connected(
                        request, asyncio.to_thread(manager.await_load, result["operation_id"]),
                    )
                    if not reloaded:
                        raise HTTPException(status_code=503, detail="Engine not available")
                    state = manager.get_status()
                    if not state.get("loaded"):
                        raise HTTPException(status_code=503, detail="Engine not available")
            events = manager.stream_text(variant, prompt, max_tokens, temperature, top_p=top_p, top_k=top_k,
                                         repetition_penalty=repetition_penalty)
            start = await _while_client_connected(request, anext(events))
            if not isinstance(start, TextStart):
                raise RuntimeError("Missing engine start frame")
            wire = TextWire(kind, variant, start.input_tokens,
                            chat_prompt=prompt if isinstance(prompt, ChatPrompt) else None)
            if not stream:
                async def collect():
                    pieces = []
                    calls = []
                    async for event in events:
                        if isinstance(event, TextEnd):
                            return wire.json_result("".join(pieces), event, calls)
                        for part in wire.consume(event):
                            if isinstance(part, ToolCall):
                                calls.append(part)
                            else:
                                pieces.append(part)
                    raise RuntimeError("Missing engine terminal frame")

                return await _while_client_connected(request, collect())

            async def sse_body():
                pieces = []
                try:
                    for frame in wire.start():
                        yield frame
                    async for event in events:
                        if isinstance(event, TextEnd):
                            for frame in wire.finish("".join(pieces), event, options.get("include_usage") is True):
                                yield frame
                            return
                        for part in wire.consume(event):
                            if kind == "responses":
                                pieces.append(part)
                            yield wire.delta(part)
                    yield wire.failed()
                except Exception:
                    yield wire.failed()

            response = _ManagedStreamingResponse(sse_body(), release, media_type="text/event-stream",
                                                 headers={"Cache-Control": "no-cache"})
            handed_off = True
            return response
        except EngineUnavailable:
            raise HTTPException(status_code=503, detail="Engine not available") from None
        except (ContextLimitExceeded, MediaInputError) as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from None
        except ValueError:
            raise HTTPException(status_code=400, detail="Invalid prompt") from None
        except (RuntimeError, StopAsyncIteration):
            raise HTTPException(status_code=500, detail="Generation failed") from None
        finally:
            if not handed_off:
                await release()

    @app.post("/v1/chat/completions")
    async def chat_completions(request: Request, _: bool = Depends(auth)):
        body = await read_body(request)
        if engine is None:
            return await real_text("chat", request, body)
        await admit_request(request, body)
        try:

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
        body = await read_body(request)
        if engine is None:
            return await real_text("completions", request, body)
        await admit_request(request, body)
        try:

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
        body = await read_body(request)
        if engine is None:
            return await real_text("messages", request, body)
        await admit_request(request, body)
        try:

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
        body = await read_body(request)
        if engine is None:
            return await real_text("responses", request, body)
        await admit_request(request, body)
        try:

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
    def __init__(self, config: RuntimeConfig, paths: SumirePaths, manager: EngineManager | None = None):
        self.config = config
        self.paths = paths
        self.app = create_app(config, paths, manager)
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
