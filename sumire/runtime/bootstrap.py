"""
Bootstrap: startup validation, IPC, and method implementations.
"""

import os
import sys
import json
import uuid
import socket
import threading
import tempfile
from dataclasses import replace
from pathlib import Path
from typing import Dict, Any, Optional

from .paths import SumirePaths, BootstrapError
from .control import ControlProtocol, CONTROL_PROTOCOL_VERSION, MAX_FRAME_BYTES, create_error_response
from .observability import BoundedQueue, BoundedHandler, setup_observability
from .profiles import ProfileRegistry, ProfileStatus
from .config_adapter import ConfigAdapter, RuntimeConfig, DEFAULT_CONFIG
from .engine import EngineManager, parse_idle_minutes
from .server import ServerManager


BUILD_INFO = "sumire-runtime-0.1.0"


_state = {
    "state": "starting",
    "effective_config": None,
    "active_model_variant": None,
    "mtp_effective": "off",
    "engine_loaded": False,
    "ram_bytes": 0,
}


def _not_implemented(method: str) -> Dict[str, Any]:
    return {"error": create_error_response("NOT_IMPLEMENTED", "method_not_implemented", {"method": method})}


def _make_handlers(
    paths: SumirePaths,
    profiles: ProfileRegistry,
    config_adapter: ConfigAdapter,
    control: ControlProtocol,
    runtime_config: RuntimeConfig,
    engine_manager: EngineManager,
) -> Dict[str, Any]:
    def runtime_hello(params: Dict[str, Any]) -> Dict[str, Any]:
        _state["state"] = "idle_unloaded"
        real_engine = os.environ.get("SUMIRE_DEV_STUB_ENGINE") != "1"
        return {
            "protocol_version": CONTROL_PROTOCOL_VERSION,
            "build": BUILD_INFO,
            "config_revision": config_adapter._config_revision,
            "capabilities": {
                "mtp": real_engine,
                "streaming": True,
                "tools": real_engine,
                "image_input": real_engine,
                "video_input": real_engine,
            },
        }

    def runtime_status(params: Dict[str, Any]) -> Dict[str, Any]:
        engine_status = engine_manager.get_status()
        return {
            "state": _state["state"],
            "effective": _state["effective_config"] or {},
            "active": engine_status.get("variant"),
            "waiting": 0,
            "ram": _state["ram_bytes"],
            "model_variant": engine_status.get("variant"),
            "model_context_limit": engine_status["model_context_limit"],
            "effective_context_limit": engine_status["effective_context_limit"],
            "mtp_effective": engine_status.get("mtp", "off"),
            "mtp_draft_calls": engine_status["mtp_draft_calls"],
            "ngram_storage": engine_status["ngram_storage"],
            "active_requests": engine_status["active_requests"],
            "max_active_requests": engine_status["max_active_requests"],
            "hot_cache_hits": engine_status["hot_cache_hits"],
            "ssd_cache_hits": engine_status["ssd_cache_hits"],
            "model_idle_minutes": engine_status.get("idle_release_minutes", 0),
            "idle_released": engine_status.get("idle_released", False),
        }

    def config_prepare(params: Dict[str, Any]) -> Dict[str, Any]:
        patch = params.get("patch", {})
        expected_revision = params.get("expected_config_revision", 0)
        return config_adapter.prepare(patch, expected_revision)

    def persist_settings(candidate: RuntimeConfig) -> None:
        destination = paths.config_path
        destination.parent.mkdir(parents=True, exist_ok=True)
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=destination.parent,
                                             prefix=".sumire-config-", delete=False) as file:
                temporary = Path(file.name)
                json.dump(candidate.to_persisted_dict(), file, allow_nan=False, indent=2)
                file.flush()
                os.fsync(file.fileno())
            os.replace(temporary, destination)
            temporary = None
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)

    def config_apply(params: Dict[str, Any]) -> Dict[str, Any]:
        result = config_adapter.apply(params.get("candidate_revision", 0), persist=persist_settings)
        if "error" in result:
            return result
        candidate = config_adapter.current_config
        actual = replace(candidate,
            api_port=runtime_config.api_port, api_bind=runtime_config.api_bind,
            api_access_log=False, api_workers=1,
            logging_level=runtime_config.logging_level,
            logging_bounded_queue_size=runtime_config.logging_bounded_queue_size,
            logging_bounded_queue_bytes=runtime_config.logging_bounded_queue_bytes,
            cache_prefix_cache_enabled=runtime_config.cache_prefix_cache_enabled,
            cache_max_prefix_entries=runtime_config.cache_max_prefix_entries,
            cache_max_hot_entries=runtime_config.cache_max_hot_entries,
            cache_hot_cache_enabled=runtime_config.cache_hot_cache_enabled,
            cache_hot_cache_mib=runtime_config.cache_hot_cache_mib,
            cache_ssd_cache_enabled=runtime_config.cache_ssd_cache_enabled,
            cache_ssd_cache_gib=runtime_config.cache_ssd_cache_gib,
            cache_max_ssd_entries=runtime_config.cache_max_ssd_entries,
            cache_ngram_in_ram=runtime_config.cache_ngram_in_ram,
        )
        engine_manager.runtime_config = actual
        _state["effective_config"] = actual.to_dict()
        return {**result, "requested": result["effective"], "effective": _state["effective_config"]}

    def config_abort(params: Dict[str, Any]) -> Dict[str, Any]:
        candidate_revision = params.get("candidate_revision", 0)
        return config_adapter.abort(candidate_revision)

    def worker_shutdown(params: Dict[str, Any]) -> Dict[str, Any]:
        mode = params.get("mode", "drain")
        if mode not in ("drain", "immediate"):
            return {"error": create_error_response("CONTROL_PROTOCOL_ERROR", "invalid_shutdown_mode", {})}
        engine_manager.begin_shutdown(immediate=mode == "immediate")
        _state["state"] = "stopped"
        control.shutdown()
        return {"ok": True}

    def engine_prepare(params: Dict[str, Any]) -> Dict[str, Any]:
        variant = params.get("variant")
        if not isinstance(variant, str) or not variant:
            return {"error": create_error_response("CONTROL_PROTOCOL_ERROR", "missing_variant", {})}
        return engine_manager.prepare(variant, mtp=params.get("mtp"))

    def engine_unload(params: Dict[str, Any]) -> Dict[str, Any]:
        return engine_manager.unload()

    def model_import(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("model.import")

    def model_verify(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("model.verify")

    def cache_clear(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("cache.clear")

    def diagnostics_start(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("diagnostics.start")

    def diagnostics_stop(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("diagnostics.stop")

    return {
        "runtime.hello": runtime_hello,
        "runtime.status": runtime_status,
        "config.prepare": config_prepare,
        "config.apply": config_apply,
        "config.abort": config_abort,
        "worker.shutdown": worker_shutdown,
        "engine.prepare": engine_prepare,
        "engine.unload": engine_unload,
        "model.import": model_import,
        "model.verify": model_verify,
        "cache.clear": cache_clear,
        "diagnostics.start": diagnostics_start,
        "diagnostics.stop": diagnostics_stop,
    }


def main() -> int:
    try:
        paths = SumirePaths.from_env()
    except BootstrapError as e:
        return e.exit_code

    ipc_fd = int(os.environ.get("SUMIRE_IPC_FD", "3"))

    profiles = ProfileRegistry(paths.profiles_dir / "models")
    config_adapter = ConfigAdapter(
        paths.contracts_dir / "config.schema.json",
        paths.profiles_dir / "models",
    )

    bounded_queue = BoundedQueue(max_items=256, max_bytes=512 * 1024)
    setup_observability(bounded_queue)

    control = ControlProtocol(ipc_fd, paths, BUILD_INFO)

    # Load initial config (use DEFAULT_CONFIG if file is missing or invalid)
    try:
        cfg = config_adapter.load_and_validate(paths.config_path)
        runtime_config = cfg
    except (OSError, ValueError):
        runtime_config = DEFAULT_CONFIG

    try:
        setup_overrides = os.environ.get("SUMIRE_SETUP_TUNING")
        if setup_overrides is not None:
            runtime_config = config_adapter.load_startup_overrides(setup_overrides)
        port = int(os.environ.get("SUMIRE_PORT", str(runtime_config.api_port)))
        bind = os.environ.get("SUMIRE_HOST", runtime_config.api_bind)
        if not 1024 <= port <= 65535 or bind not in {"127.0.0.1", "0.0.0.0"}:
            raise ValueError("Invalid inference endpoint")
        runtime_config = replace(runtime_config, api_port=port, api_bind=bind)
    except ValueError:
        print("Invalid worker configuration", file=sys.stderr)
        return 78
    _state["effective_config"] = runtime_config.to_dict()

    try:
        idle_minutes = parse_idle_minutes(os.environ.get("SUMIRE_MODEL_IDLE_MINUTES"))
    except ValueError:
        print("Invalid SUMIRE_MODEL_IDLE_MINUTES", file=sys.stderr)
        return 78

    # Create engine manager with loaded config
    engine_manager = EngineManager(paths, profiles, config_adapter, control, runtime_config,
                                   idle_minutes=idle_minutes)

    handlers = _make_handlers(paths, profiles, config_adapter, control, runtime_config, engine_manager)
    for method, handler in handlers.items():
        control.register_handler(method, handler)

    try:
        server_manager = ServerManager(runtime_config, paths, engine_manager)
        server_manager.start()
    except (RuntimeError, ValueError):
        print("Inference listener startup failed", file=sys.stderr)
        return 78
    try:
        control.run()
    finally:
        server_manager.stop()
        engine_manager.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())