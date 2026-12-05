"""
Engine management for Sumire runtime.

Provides model loading/unloading via EnginePool with progress reporting.
Synchronous implementation for bootstrap IPC - actual async loading is
delegated to the native side when needed.
"""

import os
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
    Manages engine lifecycle via EnginePool.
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
        
        self._engine_pool = None
        self._operations: Dict[str, EngineOperation] = {}
        self._lock = threading.Lock()
        self._current_variant: Optional[str] = None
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
        if not model_path.exists():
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
        op = None
        with self._lock:
            op = self._operations.get(operation_id)
            if not op:
                return
            op.state = state
            op.completed_at = time.time()
            if error:
                op.error = error
        # Send final progress event (outside lock)
        self.control.send_progress(
            op.operation_id,
            "completed" if state == EngineState.LOADED else "failed",
            {"progress": 1.0 if state == EngineState.LOADED else 0.0, "error": error or ""}
        )
    
    def prepare(self, variant: str) -> Dict[str, Any]:
        """
        Prepare/load engine for variant.
        Returns operation_id for async tracking.
        """
        # Check if already loaded
        if self._current_variant == variant and self._engine_pool is not None:
            return {
                "operation_id": "",
                "state": "loaded",
                "variant": variant,
            }
        
        # Validate variant exists and is verified
        profile = self.profiles.get(variant)
        if not profile:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_found", {"variant": variant})}
        
        if profile.status != ProfileStatus.VERIFIED:
            return {"error": create_error_response("MODEL_NOT_FOUND", "variant_not_verified", {"variant": variant})}
        
        # Check model path exists
        model_path = self._get_model_path(variant)
        if not model_path:
            return {"error": create_error_response("MODEL_NOT_FOUND", "model_path_not_found", {"variant": variant})}
        
        # Create operation - for bootstrap we just validate and return loading
        # The native side will handle actual loading via operation.progress events
        op = self._create_operation(variant)
        
        # Send initial progress events synchronously (no background threads)
        self._update_operation(op.operation_id, phase="resolving", progress=0.1)
        self._update_operation(op.operation_id, phase="validating", progress=0.3)
        self._update_operation(op.operation_id, phase="loading_model", progress=0.6)
        
        # Mark as loaded immediately (simulated for bootstrap testing)
        with self._lock:
            self._engine_pool = True  # Mark as loaded (placeholder)
            self._current_variant = variant
            self._state["engine_loaded"] = True
            mtp_setting = self.runtime_config.generation_mtp_by_variant.get(variant, "off")
            mtp_setting = self._validate_mtp(variant, mtp_setting)
            self._state["mtp_effective"] = mtp_setting
        
        self._update_operation(op.operation_id, phase="configuring_mtp", progress=0.8)
        self._update_operation(op.operation_id, phase="ready", progress=1.0)
        self._complete_operation(op.operation_id, EngineState.LOADED)
        
        # Send engine.ready event (outside lock)
        self.control._send_event("engine.ready", operation_id=op.operation_id, variant=variant)
        
        return {
            "operation_id": op.operation_id,
            "state": "loaded",
            "variant": variant,
        }
    
    def unload(self) -> Dict[str, Any]:
        """Unload current engine."""
        # Always succeed - unload is idempotent
        variant = self._current_variant
        
        try:
            # Create operation for tracking
            op = self._create_operation(variant or "unknown", "unloading")
            self._update_operation(op.operation_id, phase="unloading", progress=0.5)
            
            with self._lock:
                self._engine_pool = None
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
                self._engine_pool = None
                self._current_variant = None
                self._state["engine_loaded"] = False
                self._state["mtp_effective"] = "off"
            return {"ok": True}
    
    def get_status(self) -> Dict[str, Any]:
        """Get current engine status."""
        return {
            "loaded": self._engine_pool is not None,
            "variant": self._current_variant,
            "mtp": self._state.get("mtp_effective", "off"),
        }
    
    def shutdown(self) -> None:
        """Shutdown engine manager."""
        with self._lock:
            self._engine_pool = None
            self._current_variant = None
            self._state["engine_loaded"] = False
            self._state["mtp_effective"] = "off"