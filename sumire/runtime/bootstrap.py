"""
Bootstrap: startup validation, IPC, and method implementations.
"""

import os
import sys
import json
import uuid
import socket
import threading
from pathlib import Path
from typing import Dict, Any, Optional

from .paths import SumirePaths, BootstrapError
from .control import ControlProtocol, CONTROL_PROTOCOL_VERSION, MAX_FRAME_BYTES, create_error_response
from .observability import BoundedQueue, BoundedHandler, setup_observability
from .profiles import ProfileRegistry, ProfileStatus
from .config_adapter import ConfigAdapter, RuntimeConfig, DEFAULT_CONFIG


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


def _make_handlers(paths: SumirePaths, profiles: ProfileRegistry, config_adapter: ConfigAdapter, control: ControlProtocol) -> Dict[str, Any]:
    def runtime_hello(params: Dict[str, Any]) -> Dict[str, Any]:
        _state["state"] = "idle_unloaded"
        return {
            "protocol_version": CONTROL_PROTOCOL_VERSION,
            "build": BUILD_INFO,
            "config_revision": config_adapter._config_revision,
            "capabilities": {
                "mtp": True,
                "streaming": True,
                "tools": False,
            },
        }

    def runtime_status(params: Dict[str, Any]) -> Dict[str, Any]:
        return {
            "state": _state["state"],
            "effective": _state["effective_config"] or {},
            "active": _state["active_model_variant"],
            "waiting": 0,
            "ram": _state["ram_bytes"],
            "model_variant": _state["active_model_variant"],
            "mtp_effective": _state["mtp_effective"],
        }

    def config_prepare(params: Dict[str, Any]) -> Dict[str, Any]:
        patch = params.get("patch", {})
        expected_revision = params.get("expected_config_revision", 0)
        return config_adapter.prepare(patch, expected_revision)

    def config_apply(params: Dict[str, Any]) -> Dict[str, Any]:
        candidate_revision = params.get("candidate_revision", 0)
        result = config_adapter.apply(candidate_revision)
        if "error" not in result:
            _state["effective_config"] = result.get("effective", {})
        return result

    def config_abort(params: Dict[str, Any]) -> Dict[str, Any]:
        candidate_revision = params.get("candidate_revision", 0)
        return config_adapter.abort(candidate_revision)

    def worker_shutdown(params: Dict[str, Any]) -> Dict[str, Any]:
        mode = params.get("mode", "drain")
        _state["state"] = "stopped"
        control.shutdown()
        return {"ok": True}

    def engine_prepare(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("engine.prepare")

    def engine_unload(params: Dict[str, Any]) -> Dict[str, Any]:
        return _not_implemented("engine.unload")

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

    profiles = ProfileRegistry(paths.root / "profiles" / "models")
    config_adapter = ConfigAdapter(
        paths.root / "contracts" / "config.schema.json",
        paths.root / "profiles" / "models",
    )

    bounded_queue = BoundedQueue(max_items=256, max_bytes=512 * 1024)
    setup_observability(bounded_queue)

    control = ControlProtocol(ipc_fd, paths, BUILD_INFO)

    handlers = _make_handlers(paths, profiles, config_adapter, control)
    for method, handler in handlers.items():
        control.register_handler(method, handler)

    try:
        cfg = config_adapter.load_and_validate(paths.config_path)
        _state["effective_config"] = cfg.to_dict()
    except Exception:
        _state["effective_config"] = {}

    control.run()
    return 0


if __name__ == "__main__":
    sys.exit(main())