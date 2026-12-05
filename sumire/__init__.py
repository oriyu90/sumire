# SPDX-License-Identifier: Apache-2.0
"""
sumire: LLM inference server, optimized for your Mac

This package provides native Apple Silicon GPU acceleration using
Apple's MLX framework and mlx-lm for LLMs.

Features:
- Continuous batching via vLLM-style scheduler
- OpenAI-compatible API server
- Paged KV cache with prefix sharing
- Tiered cache (GPU + paged SSD offloading)
"""

import os
import sys

from sumire._version import __version__

# Apple's Metal driver reads this once, when the process creates its GPU device,
# and relaxes the compute preemption timeout behind ImpactingInteractivity kills.
if sys.platform == "darwin":
    os.environ.setdefault("AGX_RELAX_CDM_CTXSTORE_TIMEOUT", "1")
    # macOS: unwires an idle process's GPU memory unless MLX renews its residency.
    os.environ.setdefault("MLX_METAL_RESIDENCY_REFRESH_INTERVAL_MS", "1000")

_LAZY = {
    "Request": "sumire.request",
    "RequestOutput": "sumire.request",
    "RequestStatus": "sumire.request",
    "SamplingParams": "sumire.request",
    "Scheduler": "sumire.scheduler",
    "SchedulerConfig": "sumire.scheduler",
    "SchedulerOutput": "sumire.scheduler",
    "EngineCore": "sumire.engine_core",
    "AsyncEngineCore": "sumire.engine_core",
    "EngineConfig": "sumire.engine_core",
    "BlockAwarePrefixCache": "sumire.cache.prefix_cache",
    "PagedCacheManager": "sumire.cache.paged_cache",
    "CacheBlock": "sumire.cache.paged_cache",
    "BlockTable": "sumire.cache.paged_cache",
    "PrefixCacheStats": "sumire.cache.stats",
    "PagedCacheStats": "sumire.cache.stats",
    "CacheStats": "sumire.cache.stats",
    "get_registry": "sumire.model_registry",
    "ModelOwnershipError": "sumire.model_registry",
}


def __getattr__(name: str):
    import importlib
    if name in _LAZY:
        mod = importlib.import_module(_LAZY[name])
        attr = "PagedCacheStats" if name == "CacheStats" else name
        val = getattr(mod, attr)
        globals()[name] = val
        return val
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")

__all__ = [
    # Request management
    "Request",
    "RequestOutput",
    "RequestStatus",
    "SamplingParams",
    # Scheduler
    "Scheduler",
    "SchedulerConfig",
    "SchedulerOutput",
    # Engine
    "EngineCore",
    "AsyncEngineCore",
    "EngineConfig",
    # Model registry
    "get_registry",
    "ModelOwnershipError",
    # Prefix cache (paged SSD-only)
    "BlockAwarePrefixCache",
    # Paged cache (memory efficiency)
    "PagedCacheManager",
    "CacheBlock",
    "BlockTable",
    "PagedCacheStats",
    "CacheStats",  # Backward compatibility alias
    # Version
    "__version__",
]
