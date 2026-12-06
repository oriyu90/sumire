"""
Sumire runtime package.
"""

from .paths import BootstrapError, SumirePaths
from .control import ControlProtocol, CONTROL_PROTOCOL_VERSION, MAX_FRAME_BYTES
from .observability import BoundedHandler, BoundedQueue, setup_observability
from .profiles import ModelProfile, ProfileRegistry
from .config_adapter import ConfigAdapter, DEFAULT_CONFIG, RuntimeConfig
from .server import create_app, ServerManager, StubEngine
from .engine import EngineManager, EngineState, EngineOperation

def main() -> int:
    from .bootstrap import main as run_bootstrap

    return run_bootstrap()


__all__ = [
    "SumirePaths",
    "ControlProtocol",
    "CONTROL_PROTOCOL_VERSION",
    "MAX_FRAME_BYTES",
    "BoundedHandler",
    "BoundedQueue",
    "setup_observability",
    "ModelProfile",
    "ProfileRegistry",
    "ConfigAdapter",
    "DEFAULT_CONFIG",
    "RuntimeConfig",
    "BootstrapError",
    "main",
    "create_app",
    "ServerManager",
    "StubEngine",
    "EngineManager",
    "EngineState",
    "EngineOperation",
]