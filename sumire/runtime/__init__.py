"""
Sumire runtime package.
"""

from .paths import SumirePaths
from .control import ControlProtocol, CONTROL_PROTOCOL_VERSION, MAX_FRAME_BYTES
from .observability import BoundedHandler, BoundedQueue, setup_observability
from .profiles import ModelProfile, ProfileRegistry
from .config_adapter import ConfigAdapter, DEFAULT_CONFIG
from .bootstrap import BootstrapError, main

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
    "BootstrapError",
    "main",
]