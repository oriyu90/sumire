"""
Engine management for Sumire runtime.

Interleaves Qwen4 text requests on a single owner thread (MTP remains serial).
The control socket is not blocked by the model load.
"""

import asyncio
import os
from concurrent.futures import ThreadPoolExecutor
from contextlib import aclosing
import uuid
import threading
import time
from pathlib import Path
from typing import Dict, Any, Optional
from dataclasses import dataclass, field
from enum import Enum

from .config_adapter import RuntimeConfig
from .profiles import ProfileRegistry, ProfileStatus
from .control import create_error_response
from .qwen4_text import Qwen4TextModel


class EngineUnavailable(RuntimeError):
    pass


class ContextLimitExceeded(ValueError):
    def __init__(self, input_tokens: int, output_tokens: int, limit: int):
        super().__init__(f"Input ({input_tokens} tokens) + requested output ({output_tokens} tokens) "
                         f"exceeds the effective context limit ({limit} tokens)")


@dataclass(frozen=True)
class TextStart:
    input_tokens: int


@dataclass(frozen=True)
class TextEnd:
    output_tokens: int
    reason: str


class EngineState(Enum):
    UNLOADED = "unloaded"
    LOADING = "loading"
    LOADED = "loaded"
    FAILED = "failed"
    UNLOADING = "unloading"


@dataclass
class EngineOperation:
    operation_id: str
    variant: str
    state: EngineState
    progress: float = 0.0
    phase: str = ""
    error: Optional[str] = None
    created_at: float = field(default_factory=time.time)
    completed_at: Optional[float] = None


class EngineManager:
    """
    Runs in the bootstrap process and communicates via IPC progress events.
    """
    
    def __init__(
        self,
        paths,
        profiles: ProfileRegistry,
        config_adapter,
        control,
        runtime_config: RuntimeConfig,
    ):
        self.paths = paths
        self.profiles = profiles
        self.config_adapter = config_adapter
        self.control = control
        self.runtime_config = runtime_config
        
        self._model: Optional[Qwen4TextModel] = None
        self._executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="sumire-inference")
        self._loading = False
        self._stopping = False
        self._stop_generation = threading.Event()
        self._active_generation = 0
        self._operations: Dict[str, EngineOperation] = {}
        self._lock = threading.Lock()
        self._current_variant: Optional[str] = None
        self._model_context_limit: Optional[int] = None
        self._state = {
            "engine_loaded": False,
            "mtp_effective": "off",
        }
        
    def _get_model_path(self, variant: str) -> Optional[Path]:
        """Resolve model path from profile."""
        profile = self.profiles.get(variant)
        if not profile:
            return None
        
        # Model path: <SUMIRE_ROOT>/Models/<variant>/<revision>
        model_path = self.paths.models_dir / variant / profile.revision
        if not model_path.is_dir():
            return None
        return model_path
    
    def _validate_mtp(self, variant: str, mtp_setting: str) -> str:
        """Validate and adjust MTP setting for variant."""
        profile = self.profiles.get(variant)
        if not profile:
            return "off"
        
        if profile.status == ProfileStatus.PENDING_VERIFICATION:
            if mtp_setting == "on":
                return "request_fallback"
        
        if not profile.mtp and mtp_setting != "off":
            return "off"
        
        return mtp_setting
    
    def _create_operation(self, variant: str, initial_phase: str = "initializing") -> EngineOperation:
        """Create a new engine operation."""
        op = EngineOperation(
            operation_id=str(uuid.uuid4()),
            variant=variant,
            state=EngineState.LOADING,
            phase=initial_phase,
            progress=0.0,
        )
        with self._lock:
            self._operations[op.operation_id] = op
        return op
    
    def _update_operation(self, operation_id: str, **kwargs) -> None:
        """Update operation state and send progress event."""
        op = None
        with self._lock:
            op = self._operations.get(operation_id)
            if not op:
                return
            for k, v in kwargs.items():
                setattr(op, k, v)
        if "progress" in kwargs or "phase" in kwargs:
            # Send progress event (outside lock to avoid deadlock with control._lock)
            self.control.send_progress(op.operation_id, op.phase, {"progress": op.progress})
    
    def _complete_operation(self, operation_id: str, state: EngineState, error: Optional[str] = None) -> None:
        """Mark operation as complete."""
        with self._lock:
            op = self._operations.pop(operation_id, None)
            if not op:
                return
            op.state = state
            op.completed_at = time.time()
            if error:
                op.error = error
        # Send final progress event (outside lock)
        try:
            self.control.send_progress(
                op.operation_id,
                "failed" if state == EngineState.FAILED else "completed",
                {"progress": 0.0 if state == EngineState.FAILED else 1.0, "error": error or ""},
            )
        except OSError:
            pass  # Parent disconnected during shutdown.
    
    def prepare(self, variant: str, mtp: str | None = None) -> Dict[str, Any]:
        """
        Prepare/load engine for variant.
        Returns operation_id for async tracking.
        """
        mode = mtp if mtp is not None else self.runtime_config.generation_mtp_by_variant.get(variant, "off")
        if mode not in ("on", "off"):
            return {"error": create_error_response("CONFIG_INVALID", "invalid_mtp_mode", {})}
        with self._lock:
            if self._stopping or self._loading:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_loading", {})}
            if (self._current_variant == variant and self._state["engine_loaded"]
                    and self._state["mtp_effective"] == mode):
                return {"operation_id": "", "state": "loaded", "variant": variant}
            if self._state["engine_loaded"]:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_unload_required", {})}
        
        # Validate variant exists and is verified
        profile = self.profiles.get(variant)
        if not profile:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_found", {"variant": variant})}
        
        if profile.status != ProfileStatus.VERIFIED:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_verified", {"variant": variant})}
        
        if mode == "on" and not profile.mtp:
            return {"error": create_error_response("CONFIG_INVALID", "unsupported_mtp_mode", {})}

        # Check model path exists
        model_path = self._get_model_path(variant)
        if not model_path:
            return {"error": create_error_response("MODEL_NOT_FOUND", "model_path_not_found", {"variant": variant})}
        
        op = self._create_operation(variant)
        with self._lock:
            self._loading = True
        if os.environ.get("SUMIRE_DEV_STUB_ENGINE") == "1":
            self._load(op, model_path, mode)
            return {"operation_id": op.operation_id, "state": "loaded", "variant": variant}
        self._executor.submit(self._load, op, model_path, mode, profile.context_limit)
        return {"operation_id": op.operation_id, "state": "loading", "variant": variant}

    def _load(self, op: EngineOperation, path: Path, mode: str, profile_limit: int | None = None) -> None:
        model_limit = None
        try:
            self._update_operation(op.operation_id, phase="loading_model", progress=0.1)
            # Explicitly isolated fixture mode; the distribution parent does not pass it.
            if os.environ.get("SUMIRE_DEV_STUB_ENGINE") != "1":
                if type(profile_limit) is not int or profile_limit < 2:
                    raise ValueError("Invalid model profile context limit")
                self._model = Qwen4TextModel(
                    path, mtp=(mode == "on"), config=self.runtime_config,
                    cache_dir=self.paths.cache_dir / "Qwen4Prefill", cache_namespace=f"{op.variant}:{path.name}",
                )
                model_limit = min(profile_limit, self._model.context_limit)
        except Exception:
            with self._lock:
                self._loading = False
            self._complete_operation(op.operation_id, EngineState.FAILED, "ENGINE_LOAD_FAILED")
            return
        with self._lock:
            self._current_variant = op.variant
            self._model_context_limit = model_limit
            self._state["engine_loaded"] = True
            self._state["mtp_effective"] = "on" if self._model is not None and self._model.mtp_enabled else "off"
            self._loading = False
        self._complete_operation(op.operation_id, EngineState.LOADED)
        try:
            self.control._send_event("engine.ready", operation_id=op.operation_id, variant=op.variant,
                                     progress={"mtp_effective": self._state["mtp_effective"]})
        except OSError:
            pass

    async def generate_chat(self, variant: str, messages: list[dict], max_tokens: int, temperature: float):
        pieces: list[str] = []
        input_tokens = output_tokens = 0
        async with aclosing(self.stream_text(variant, messages, max_tokens, temperature)) as events:
            async for event in events:
                if isinstance(event, TextStart):
                    input_tokens = event.input_tokens
                elif isinstance(event, TextEnd):
                    output_tokens = event.output_tokens
                else:
                    pieces.append(event)
        return "".join(pieces), input_tokens, output_tokens

    @property
    def max_active_requests(self) -> int:
        if self._state["mtp_effective"] == "on":
            return 1
        return self.runtime_config.admission_max_active_requests

    async def stream_text(self, variant, prompt, max_tokens, temperature, *,
                          top_p=None, top_k=None, repetition_penalty=None):
        cancel = threading.Event()
        with self._lock:
            if (self._stopping or self._active_generation >= self.max_active_requests or not self._state["engine_loaded"]
                    or variant != self._current_variant):
                raise EngineUnavailable()
            self._active_generation += 1
            cfg = self.runtime_config
            context_limit = self._effective_context_limit(cfg)
        sampling = {
            "temperature": temperature,
            "top_p": cfg.generation_top_p if top_p is None else top_p,
            "top_k": cfg.generation_top_k if top_k is None else top_k,
            "repetition_penalty": cfg.generation_repetition_penalty if repetition_penalty is None else repetition_penalty,
            "prefill_step_size": cfg.context_prefill_step_size,
        }
        generator = self._text_events(prompt, max_tokens, sampling, context_limit, cancel)
        try:
            while True:
                future = asyncio.wrap_future(self._executor.submit(next, generator, None))
                event = await asyncio.shield(future)
                if event is None:
                    break
                yield event
        except asyncio.CancelledError:
            cancel.set()
            try:
                await asyncio.shield(future)
            except (asyncio.CancelledError, Exception):
                pass
            raise
        finally:
            # A closed HTTP body may leave the MLX iterator suspended at yield.
            # Close it on its owning executor before admitting another request.
            cancel.set()
            try:
                await asyncio.shield(asyncio.wrap_future(self._executor.submit(generator.close)))
            finally:
                with self._lock:
                    self._active_generation -= 1

    def _text_events(self, prompt, max_tokens, sampling, context_limit, cancel):
        model = self._model
        if model is None or cancel.is_set() or self._stop_generation.is_set():
            raise EngineUnavailable()
        ids = model.tokenizer.encode_text(prompt) if isinstance(prompt, str) else model.tokenizer.encode_chat(prompt)
        if not ids:
            raise ValueError("Prompt is empty")
        if len(ids) + max_tokens > context_limit:
            raise ContextLimitExceeded(len(ids), max_tokens, context_limit)
        yield TextStart(len(ids))
        output_tokens = 0

        def count_token():
            nonlocal output_tokens
            output_tokens += 1

        generator = model.generate(ids, max_tokens=max_tokens, on_token=count_token, **sampling)
        try:
            while not cancel.is_set() and not self._stop_generation.is_set():
                part = next(generator, None)
                if cancel.is_set() or self._stop_generation.is_set():
                    raise EngineUnavailable()
                if part is None:
                    yield TextEnd(output_tokens, "length" if output_tokens >= max_tokens else "stop")
                    return
                if part:
                    yield part
            raise EngineUnavailable()
        finally:
            generator.close()
    
    def unload(self) -> Dict[str, Any]:
        """Unload current engine."""
        with self._lock:
            if self._loading or self._active_generation:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_busy", {})}
            variant = self._current_variant
            self._state["engine_loaded"] = False
            self._model_context_limit = None
            release = self._executor.submit(self._release_model)
        release.result()
        
        try:
            # Create operation for tracking
            op = self._create_operation(variant or "unknown", "unloading")
            self._update_operation(op.operation_id, phase="unloading", progress=0.5)
            
            with self._lock:
                self._current_variant = None
                self._state["engine_loaded"] = False
                self._state["mtp_effective"] = "off"
            
            self._complete_operation(op.operation_id, EngineState.UNLOADED)
            # Send engine.unloaded event (outside lock)
            if variant:
                self.control._send_event("engine.unloaded", operation_id=op.operation_id, variant=variant)
            
            return {"ok": True}
        except Exception:
            # Unload should never fail - return ok even on internal errors
            with self._lock:
                self._current_variant = None
                self._state["engine_loaded"] = False
                self._state["mtp_effective"] = "off"
            return {"ok": True}
    
    def _effective_context_limit(self, config: RuntimeConfig) -> int:
        configured = config.context_max_total_tokens
        if self._model_context_limit is None:
            return configured
        return min(configured, self._model_context_limit)

    def get_status(self) -> Dict[str, Any]:
        with self._lock:
            return {
                "loaded": self._state["engine_loaded"],
                "variant": self._current_variant,
                "model_context_limit": self._model_context_limit,
                "effective_context_limit": self._effective_context_limit(self.runtime_config),
                "mtp": self._state["mtp_effective"],
                "mtp_draft_calls": getattr(self._model, "draft_calls", 0),
                "ngram_storage": getattr(self._model, "ple_mode", "mmap"),
                "active_requests": self._active_generation,
                "max_active_requests": self.max_active_requests,
                "hot_cache_hits": getattr(getattr(self._model, "prompt_cache", None), "hot_hits", 0),
                "ssd_cache_hits": getattr(getattr(self._model, "prompt_cache", None), "ssd_hits", 0),
            }

    def _release_model(self) -> None:
        if self._model is not None:
            close = getattr(self._model.model, "close", None)
            if close is not None:
                close()
            self._model = None
            import mlx.core as mx
            mx.clear_cache()

    def begin_shutdown(self, *, immediate: bool) -> None:
        with self._lock:
            self._stopping = True
        if immediate:
            self._stop_generation.set()

    def shutdown(self) -> None:
        self.begin_shutdown(immediate=True)
        self._executor.submit(self._release_model)
        self._executor.shutdown(wait=True)