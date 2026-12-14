"""
Engine management for Sumire runtime.

Interleaves Qwen4 text requests on a single owner thread (MTP remains serial).
The control socket is not blocked by the model load.
"""

import asyncio
import os
from concurrent.futures import ThreadPoolExecutor
from contextlib import aclosing
import re
import uuid
import threading
import time
from pathlib import Path
from typing import Dict, Any, Optional
from dataclasses import dataclass, field
from enum import Enum

from .chat_tools import ChatPrompt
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


IDLE_RELOAD_TIMEOUT_SECONDS = 300.0
IDLE_MINUTES_PATTERN = re.compile(r"[0-9]+")


def parse_idle_minutes(raw) -> int:
    """Parse SUMIRE_MODEL_IDLE_MINUTES (ASCII decimal integer, 0..1440).

    Unset or empty is 0, which keeps the model resident (never idle-released).
    """
    if raw is None:
        return 0
    text = raw.strip()
    if not text:
        return 0
    if not IDLE_MINUTES_PATTERN.fullmatch(text):
        raise ValueError(f"Invalid idle minutes value: {raw!r}")
    value = int(text)
    if value > 1440:
        raise ValueError(f"Idle minutes out of range 0..1440: {raw!r}")
    return value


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
        idle_minutes: int = 0,
    ):
        self.idle_minutes = int(idle_minutes)
        self.idle_seconds = float(self.idle_minutes) * 60.0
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
        # Idle residency: (variant, mtp mode, model context limit) of the last
        # successful load. Kept across idle release so the next authenticated
        # inference can reload the very same model with a single load.
        self._retained = None
        self._last_activity = time.monotonic()
        self._idle_wake = threading.Event()
        self._load_done = threading.Event()
        self._load_done.set()
        self._active_load_operation = None
        self._active_load_variant = None
        self._idle_transition = None
        self._idle_thread = None
        if self.idle_seconds > 0:
            self._idle_thread = threading.Thread(target=self._idle_watch, name="sumire-idle", daemon=True)
            self._idle_thread.start()
        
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
        
        return self._begin_load(variant, mode, model_path, profile.context_limit)

    def _begin_load(self, variant: str, mode: str, model_path: Path, profile_limit, *,
                    retained_only: bool = False) -> Dict[str, Any]:
        """Start one model load and track it as the single pending load."""
        with self._lock:
            if self._stopping or (retained_only and (self._retained is None or self._retained[:2] != (variant, mode))):
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_not_loaded", {})}
            if self._loading:
                if retained_only and self._active_load_variant == variant:
                    return {"operation_id": self._active_load_operation, "state": "loading", "variant": variant}
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_loading", {})}
            if self._state["engine_loaded"]:
                if self._current_variant == variant and self._state["mtp_effective"] == mode:
                    return {"operation_id": "", "state": "loaded", "variant": variant}
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_unload_required", {})}
            # Created inline: _create_operation would take this same lock,
            # which is a non-reentrant threading.Lock.
            operation = EngineOperation(
                operation_id=str(uuid.uuid4()),
                variant=variant,
                state=EngineState.LOADING,
                phase="initializing",
                progress=0.0,
            )
            self._operations[operation.operation_id] = operation
            self._loading = True
            reload_start = (self._retained is not None and not self._state["engine_loaded"]
                            and self._retained[0] == variant)
            self._active_load_operation = operation.operation_id
            self._active_load_variant = variant
            self._load_done.clear()
            if os.environ.get("SUMIRE_DEV_STUB_ENGINE") != "1":
                self._executor.submit(self._load, operation, model_path, mode, profile_limit, reload_start)
                return {"operation_id": operation.operation_id, "state": "loading", "variant": variant}
        if reload_start:
            try:
                self.control._send_event("engine.reloading", operation_id=operation.operation_id,
                                         variant=variant, progress={"reason": "idle"})
            except OSError:
                pass
        if os.environ.get("SUMIRE_DEV_STUB_ENGINE") == "1":
            self._load(operation, model_path, mode)
            return {"operation_id": operation.operation_id, "state": "loaded", "variant": variant}
        return {"operation_id": operation.operation_id, "state": "loading", "variant": variant}

    def ensure_loaded(self) -> Dict[str, Any]:
        """Load the retained model for the next inference. Concurrent callers share one load."""
        with self._lock:
            if self._state["engine_loaded"]:
                return {"operation_id": "", "state": "loaded"}
            if self._retained is None:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_not_loaded", {})}
            if self._loading:
                return {"operation_id": self._active_load_operation, "state": "loading"}
            if self._stopping:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_stopping", {})}
            variant, mode, _ = self._retained
        profile = self.profiles.get(variant)
        if not profile:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_found", {"variant": variant})}
        if profile.status != ProfileStatus.VERIFIED:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_verified", {"variant": variant})}
        if mode == "on" and not profile.mtp:
            return {"error": create_error_response("CONFIG_INVALID", "unsupported_mtp_mode", {})}
        model_path = self._get_model_path(variant)
        if not model_path:
            return {"error": create_error_response("MODEL_NOT_FOUND", "model_path_not_found", {"variant": variant})}
        return self._begin_load(variant, mode, model_path, profile.context_limit, retained_only=True)

    def await_load(self, operation_id: str, timeout: float = IDLE_RELOAD_TIMEOUT_SECONDS) -> bool:
        """Block until the tracked load finishes; True when the engine ends up loaded."""
        deadline = time.monotonic() + timeout
        while True:
            with self._lock:
                if self._active_load_operation != operation_id:
                    return self._state["engine_loaded"]
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            self._load_done.wait(min(remaining, 0.25))

    def touch_activity(self) -> None:
        """Restart the idle countdown after model activity (admission or generation)."""
        with self._lock:
            self._last_activity = time.monotonic()
        self._idle_wake.set()

    def _idle_watch(self) -> None:
        while not self._stop_generation.is_set():
            self._idle_wake.clear()
            deadline = None
            with self._lock:
                if self._stopping:
                    return
                if self.idle_seconds > 0 and self._state["engine_loaded"]:
                    deadline = self._last_activity + self.idle_seconds
            if deadline is None:
                self._idle_wake.wait(30.0)
                continue
            remaining = deadline - time.monotonic()
            if remaining > 0:
                self._idle_wake.wait(remaining)
            elif not self.check_idle_release():
                # Expired but busy (generation or load). Every exit from a busy
                # state ends with touch_activity(), so wait for the wake instead
                # of spinning on the expired deadline.
                self._idle_wake.wait(30.0)

    def check_idle_release(self) -> bool:
        """Release the model when idle elapsed and nothing is running. True when released."""
        with self._lock:
            if (self.idle_seconds <= 0 or self._stopping or self._loading
                    or self._idle_transition is not None
                    or not self._state["engine_loaded"] or self._active_generation):
                return False
            if time.monotonic() < self._last_activity + self.idle_seconds:
                return False
            variant = self._current_variant
            # Reserve the transition inside the same lock: no generation can start
            # and no second release can begin before the model is really released.
            self._state["engine_loaded"] = False
            self._state["mtp_effective"] = "off"
            self._idle_transition = variant
            # Enqueue under the reservation lock so reload cannot overtake release.
            release = self._executor.submit(self._finish_idle_release, variant)
        release.result()
        return True

    def _finish_idle_release(self, variant) -> None:
        operation = self._create_operation(variant, "unloading")
        try:
            self._release_model()
            self._complete_operation(operation.operation_id, EngineState.UNLOADED)
            self.control._send_event("engine.idle_unloaded", operation_id=operation.operation_id,
                                     variant=variant, progress={"model_idle_minutes": self.idle_minutes})
        except OSError:
            pass  # Control peer closed during shutdown.
        except Exception:
            self._complete_operation(operation.operation_id, EngineState.FAILED, "ENGINE_UNLOAD_FAILED")
        finally:
            with self._lock:
                self._current_variant = None
                self._idle_transition = None

    def _load(self, op: EngineOperation, path: Path, mode: str, profile_limit: int | None = None,
              reloading: bool = False) -> None:
        model_limit = None
        try:
            if reloading:
                try:
                    self.control._send_event("engine.reloading", operation_id=op.operation_id,
                                             variant=op.variant, progress={"reason": "idle"})
                except OSError:
                    pass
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
                self._active_load_operation = None
                self._active_load_variant = None
                self._load_done.set()
            self._complete_operation(op.operation_id, EngineState.FAILED, "ENGINE_LOAD_FAILED")
            return
        with self._lock:
            self._current_variant = op.variant
            self._model_context_limit = model_limit
            self._state["engine_loaded"] = True
            self._state["mtp_effective"] = "on" if self._model is not None and self._model.mtp_enabled else "off"
            self._loading = False
            self._retained = (op.variant, mode, model_limit)
            self._last_activity = time.monotonic()
            self._active_load_operation = None
            self._active_load_variant = None
            self._idle_transition = None  # a completed load supersedes an idle release
            self._load_done.set()
        self.touch_activity()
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
        if self._state["engine_loaded"]:
            return (1 if self._state["mtp_effective"] == "on"
                    else self.runtime_config.admission_max_active_requests)
        # Idle residency: a retained MTP-ON model serializes the reload too.
        if self._retained is not None and self._retained[1] == "on":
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
                self.touch_activity()

    def _text_events(self, prompt, max_tokens, sampling, context_limit, cancel):
        model = self._model
        if model is None or cancel.is_set() or self._stop_generation.is_set():
            raise EngineUnavailable()
        vision_options = {}
        if isinstance(prompt, ChatPrompt) and any(isinstance(turn["content"], tuple) for turn in prompt.messages):
            ids, vision_options["vision"] = model.prepare_vision(prompt)
        else:
            ids = model.tokenizer.encode_text(prompt) if isinstance(prompt, str) else model.tokenizer.encode_chat(prompt)
        if not ids:
            raise ValueError("Prompt is empty")
        if max_tokens is None:
            # Implicit budget: the configured output cap clamped to the frame
            # that is still free after the (already tokenized) prompt.
            max_tokens = min(self.runtime_config.generation_max_tokens, context_limit - len(ids))
            if max_tokens < 1:
                raise ContextLimitExceeded(len(ids), max(max_tokens, 0), context_limit)
        elif len(ids) + max_tokens > context_limit:
            raise ContextLimitExceeded(len(ids), max_tokens, context_limit)
        yield TextStart(len(ids))
        output_tokens = 0
        cached_tokens = 0
        prefill_seconds = None
        decode_seconds = 0.0
        decode_tokens = 0

        def report_cache(count):
            nonlocal cached_tokens
            cached_tokens = count

        def count_token():
            nonlocal output_tokens
            output_tokens += 1

        generator = model.generate(ids, max_tokens=max_tokens, on_token=count_token,
                                   on_cached_tokens=report_cache, **vision_options, **sampling)
        try:
            while not cancel.is_set() and not self._stop_generation.is_set():
                before = output_tokens
                start = time.perf_counter()
                part = next(generator, None)
                elapsed = time.perf_counter() - start
                if cancel.is_set() or self._stop_generation.is_set():
                    raise EngineUnavailable()
                if prefill_seconds is None:
                    prefill_seconds = elapsed
                elif output_tokens > before:
                    decode_tokens += output_tokens - before
                    decode_seconds += elapsed
                if part is None:
                    if self.control is not None:
                        try:
                            self.control._send_event("telemetry.completed", progress={
                                "input_tokens": len(ids), "cached_tokens": cached_tokens,
                                "decode_tokens": decode_tokens, "prefill_seconds": prefill_seconds,
                                "decode_seconds": decode_seconds,
                            })
                        except OSError:
                            # Parent may have closed the control socket during shutdown.
                            pass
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
            if self._loading or self._active_generation or self._idle_transition is not None:
                return {"error": create_error_response("ENGINE_NOT_READY", "engine_busy", {})}
            variant = self._current_variant
            self._retained = None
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
            self.touch_activity()
            return {"ok": True}
        except Exception:
            # Unload should never fail - return ok even on internal errors
            with self._lock:
                self._current_variant = None
                self._retained = None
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
                "idle_release_minutes": self.idle_minutes,
                "idle_released": self._retained is not None and not self._state["engine_loaded"],
                "idle_variant": (self._retained[0] if self._retained is not None
                                 and not self._state["engine_loaded"] else None),
                "idle_model_context_limit": (self._retained[2] if self._retained is not None
                                             and not self._state["engine_loaded"] else None),
            }

    def _release_model(self) -> None:
        if self._model is not None:
            close = getattr(self._model.model, "close", None)
            try:
                if close is not None:
                    close()
            finally:
                self._model = None
            try:
                import mlx.core as mx
            except ImportError:
                mx = None
            if mx is not None:
                mx.clear_cache()

    def begin_shutdown(self, *, immediate: bool) -> None:
        with self._lock:
            self._stopping = True
        if immediate:
            self._stop_generation.set()
        self._idle_wake.set()

    def shutdown(self) -> None:
        self.begin_shutdown(immediate=True)
        if self._idle_thread is not None:
            self._idle_thread.join()
        self._executor.submit(self._release_model)
        self._executor.shutdown(wait=True)