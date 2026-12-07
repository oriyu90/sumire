"""
Configuration adapter: schema validation and one-way mapping to narrow RuntimeConfig.

Config candidate lifecycle (revision semantics):
- ``_config_revision`` is the id of the newest config candidate. ``0`` means no
  candidate has been prepared since adapter creation (or since the last
  ``load_and_validate`` / ``abort``).
- ``prepare(patch, expected_revision)`` accepts only
  ``expected_revision == _config_revision``. It deep-merges the patch into a
  copy of the current config dict (nested dicts merge key-by-key; lists and
  scalars are replaced), validates the merged candidate against the config
  schema and stores it together with the new candidate revision. Exactly one
  candidate is pending at a time; preparing again from the same revision
  replaces the pending candidate (latest wins).
- ``apply(candidate_revision)`` accepts only the pending (newest) candidate.
  On success it replaces ``_current_config`` with the candidate config and
  records the previous effective config in ``_last_good_config`` - the restore
  target if a later step needs to roll back. On mismatch or invalid candidate
  it returns an error, leaves ``_current_config`` unchanged and keeps the
  pending candidate so ``abort`` can discard it.
- ``abort(candidate_revision)`` discards the pending (unapplied) candidate and
  steps the revision back; ``_current_config`` and ``_last_good_config`` are
  untouched. Aborting an applied or unknown revision is a lenient no-op that
  still returns ``{"ok": True}``.
"""

import copy
import json
import math
import os
from pathlib import Path
from dataclasses import dataclass, field
from typing import Callable, Dict, Any, Optional, Tuple
import jsonschema

from .profiles import ProfileRegistry, ProfileStatus


MIN_CONTEXT_TOKENS = 262_144
QWEN4_MAX_CONTEXT_TOKENS = 1_048_576
# A non-empty prompt always consumes at least one position. This value
# therefore imposes no separate output cap within either pinned checkpoint.
DEFAULT_OUTPUT_CEILING = QWEN4_MAX_CONTEXT_TOKENS - 1
LIMITS_VERSION = 2
_LEGACY_OUTPUT_DEFAULTS = (4_096, 131_072)


@dataclass
class RuntimeConfig:
    generation_max_tokens: int = DEFAULT_OUTPUT_CEILING
    generation_temperature: float = 0.7
    generation_top_p: float = 0.95
    generation_top_k: int = 50
    generation_repetition_penalty: float = 1.1
    generation_mtp_by_variant: Dict[str, str] = field(default_factory=dict)
    generation_stop_sequences: list = field(default_factory=list)

    admission_max_active_requests: int = 1
    admission_max_waiting_requests: int = 8
    admission_max_waiting_payload_bytes: int = 134217728
    admission_max_waiting_input_tokens: int = 131072
    admission_queue_timeout_seconds: int = 300

    context_max_total_tokens: int = MIN_CONTEXT_TOKENS
    context_system_prompt_reserved: int = 4096
    context_prefill_step_size: int = 2048

    cache_prefix_cache_enabled: bool = True
    cache_hot_cache_enabled: bool = False
    cache_max_prefix_entries: int = 1024
    cache_max_hot_entries: int = 256
    cache_hot_cache_mib: int = 256
    cache_ssd_cache_enabled: bool = False
    cache_ssd_cache_gib: int = 10
    cache_max_ssd_entries: int = 0  # 0: disk capacity alone controls retention
    cache_ngram_in_ram: bool = False

    diagnostics_max_duration_minutes: int = 10
    diagnostics_sampling_interval_seconds: int = 2

    api_port: int = 8124
    api_bind: str = "127.0.0.1"
    api_access_log: bool = False
    api_workers: int = 1

    logging_level: str = "WARNING"
    logging_bounded_queue_size: int = 256
    logging_bounded_queue_bytes: int = 524288

    def to_dict(self) -> Dict[str, Any]:
        return {
            "generation": {
                "max_tokens": self.generation_max_tokens,
                "temperature": self.generation_temperature,
                "top_p": self.generation_top_p,
                "top_k": self.generation_top_k,
                "repetition_penalty": self.generation_repetition_penalty,
                "mtp_by_variant": self.generation_mtp_by_variant,
                "stop_sequences": self.generation_stop_sequences,
            },
            "admission": {
                "max_active_requests": self.admission_max_active_requests,
                "max_waiting_requests": self.admission_max_waiting_requests,
                "max_waiting_payload_bytes": self.admission_max_waiting_payload_bytes,
                "max_waiting_input_tokens": self.admission_max_waiting_input_tokens,
                "queue_timeout_seconds": self.admission_queue_timeout_seconds,
            },
            "context": {
                "max_total_tokens": self.context_max_total_tokens,
                "system_prompt_reserved": self.context_system_prompt_reserved,
                "prefill_step_size": self.context_prefill_step_size,
            },
            "cache": {
                "prefix_cache_enabled": self.cache_prefix_cache_enabled,
                "hot_cache_enabled": self.cache_hot_cache_enabled,
                "max_prefix_entries": self.cache_max_prefix_entries,
                "max_hot_entries": self.cache_max_hot_entries,
                "hot_cache_mib": self.cache_hot_cache_mib,
                "ssd_cache_enabled": self.cache_ssd_cache_enabled,
                "ssd_cache_gib": self.cache_ssd_cache_gib,
                "max_ssd_entries": self.cache_max_ssd_entries,
                "ngram_in_ram": self.cache_ngram_in_ram,
            },
            "diagnostics": {
                "max_duration_minutes": self.diagnostics_max_duration_minutes,
                "sampling_interval_seconds": self.diagnostics_sampling_interval_seconds,
            },
            "api": {
                "port": self.api_port,
                "bind": self.api_bind,
                "access_log": self.api_access_log,
                "workers": self.api_workers,
            },
            "logging": {
                "level": self.logging_level,
                "bounded_queue_size": self.logging_bounded_queue_size,
                "bounded_queue_bytes": self.logging_bounded_queue_bytes,
            },
        }


    def to_persisted_dict(self) -> Dict[str, Any]:
        return {**self.to_dict(), "limits_version": LIMITS_VERSION}


def _migrate_legacy_limits(data: Any) -> None:
    # Only unmarked on-disk data has ambiguous historic defaults. Do not
    # normalize live patches or a newly and intentionally saved output cap.
    if not isinstance(data, dict) or "limits_version" in data:
        return
    generation = data.get("generation")
    if isinstance(generation, dict):
        cap = generation.get("max_tokens")
        if type(cap) is int and cap in _LEGACY_OUTPUT_DEFAULTS:
            generation["max_tokens"] = DEFAULT_OUTPUT_CEILING
    context = data.get("context")
    if isinstance(context, dict):
        total = context.get("max_total_tokens")
        if type(total) is int and 2_048 <= total < MIN_CONTEXT_TOKENS:
            context["max_total_tokens"] = MIN_CONTEXT_TOKENS


DEFAULT_CONFIG = RuntimeConfig()

# Sections whose consumers are bound at worker startup and cannot be updated
# in-process: ServerManager binds api.port/api.bind (and workers=1) in the
# uvicorn config when the listener starts, and the observability bounded queue
# (logging.bounded_queue_size/bytes) is built in bootstrap and in create_app.
# Changes to these sections are accepted and surfaced via ``restart_required``;
# they take effect on the next worker start. The remaining sections are not
# structurally restart-bound (see EngineManager._generate_chat, which reads
# context_max_total_tokens per call).
RESTART_REQUIRED_SECTIONS = ("api", "cache", "logging")


@dataclass
class _PendingCandidate:
    revision: int
    config: Dict[str, Any]
    restart_sections: Tuple[str, ...]


def _deep_merge(base: Dict[str, Any], patch: Dict[str, Any]) -> Dict[str, Any]:
    """Recursively merge ``patch`` into a copy of ``base``.

    Nested dicts are merged key-by-key; lists and scalars in ``patch`` replace
    the base values. Neither input is mutated: untouched branches keep the
    (already copied) base values and patched values are deep-copied.
    """
    merged = dict(base)
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = _deep_merge(merged[key], value)
        else:
            merged[key] = copy.deepcopy(value)
    return merged


class ConfigAdapter:
    def __init__(self, schema_path: Path, profiles_dir: Path):
        with open(schema_path, "r", encoding="utf-8") as f:
            self._schema = json.load(f)
        self._profiles = ProfileRegistry(profiles_dir)
        self._config_revision = 0
        self._last_good_config: Optional[RuntimeConfig] = None
        self._current_config: RuntimeConfig = DEFAULT_CONFIG
        self._pending_candidate: Optional[_PendingCandidate] = None

    @property
    def current_config(self) -> RuntimeConfig:
        """The currently effective config object.

        Consumers (bootstrap, EngineManager, ServerManager) should re-read this
        after a successful ``apply`` instead of holding the pre-apply object.
        """
        return self._current_config

    def load_and_validate(self, config_path: Path) -> RuntimeConfig:
        if not config_path.exists():
            self._current_config = DEFAULT_CONFIG
        else:
            with open(config_path, "r", encoding="utf-8") as f:
                config_data = json.load(f)
            _migrate_legacy_limits(config_data)

            try:
                jsonschema.validate(instance=config_data, schema=self._schema)
            except jsonschema.ValidationError as e:
                raise ValueError(f"CONFIG_INVALID: {e.message}")

            self._current_config = self._apply_to_settings(config_data)

        # A fresh load establishes a new baseline: any pending candidate is
        # discarded and the revision sequence restarts at 0.
        self._pending_candidate = None
        self._config_revision = 0
        return self._current_config

    def load_startup_overrides(self, encoded: str) -> RuntimeConfig:
        """Validate the non-secret native setup draft without persisting it."""
        patch = json.loads(encoded)
        if not isinstance(patch, dict) or not patch.keys() <= {"generation", "context", "cache", "admission"}:
            raise ValueError("Invalid setup overrides")
        merged = _deep_merge(self.current_config.to_dict(), patch)
        try:
            jsonschema.validate(instance=merged, schema=self._schema)
        except jsonschema.ValidationError as exc:
            raise ValueError("Invalid setup overrides") from exc
        cfg = self._apply_to_settings(merged)
        self._current_config = cfg
        return cfg

    def _apply_to_settings(self, config_data: Dict[str, Any]) -> RuntimeConfig:
        cfg = RuntimeConfig()

        gen = config_data.get("generation", {})
        cfg.generation_max_tokens = gen.get("max_tokens", cfg.generation_max_tokens)
        cfg.generation_temperature = gen.get("temperature", cfg.generation_temperature)
        cfg.generation_top_p = gen.get("top_p", cfg.generation_top_p)
        cfg.generation_top_k = gen.get("top_k", cfg.generation_top_k)
        cfg.generation_repetition_penalty = gen.get("repetition_penalty", cfg.generation_repetition_penalty)
        cfg.generation_mtp_by_variant = gen.get("mtp_by_variant", cfg.generation_mtp_by_variant)
        cfg.generation_stop_sequences = gen.get("stop_sequences", cfg.generation_stop_sequences)

        adm = config_data.get("admission", {})
        cfg.admission_max_active_requests = adm.get("max_active_requests", cfg.admission_max_active_requests)
        cfg.admission_max_waiting_requests = adm.get("max_waiting_requests", cfg.admission_max_waiting_requests)
        cfg.admission_max_waiting_payload_bytes = adm.get("max_waiting_payload_bytes", cfg.admission_max_waiting_payload_bytes)
        cfg.admission_max_waiting_input_tokens = adm.get("max_waiting_input_tokens", cfg.admission_max_waiting_input_tokens)
        cfg.admission_queue_timeout_seconds = adm.get("queue_timeout_seconds", cfg.admission_queue_timeout_seconds)

        ctx = config_data.get("context", {})
        cfg.context_max_total_tokens = ctx.get("max_total_tokens", cfg.context_max_total_tokens)
        cfg.context_system_prompt_reserved = ctx.get("system_prompt_reserved", cfg.context_system_prompt_reserved)
        cfg.context_prefill_step_size = ctx.get("prefill_step_size", cfg.context_prefill_step_size)

        cache = config_data.get("cache", {})
        cfg.cache_prefix_cache_enabled = cache.get("prefix_cache_enabled", cfg.cache_prefix_cache_enabled)
        cfg.cache_hot_cache_enabled = cache.get("hot_cache_enabled", cfg.cache_hot_cache_enabled)
        cfg.cache_max_prefix_entries = cache.get("max_prefix_entries", cfg.cache_max_prefix_entries)
        cfg.cache_max_hot_entries = cache.get("max_hot_entries", cfg.cache_max_hot_entries)
        cfg.cache_hot_cache_mib = cache.get("hot_cache_mib", cfg.cache_hot_cache_mib)
        cfg.cache_ssd_cache_enabled = cache.get("ssd_cache_enabled", cfg.cache_ssd_cache_enabled)
        cfg.cache_ssd_cache_gib = cache.get("ssd_cache_gib", cfg.cache_ssd_cache_gib)
        cfg.cache_max_ssd_entries = cache.get("max_ssd_entries", cfg.cache_max_ssd_entries)
        cfg.cache_ngram_in_ram = cache.get("ngram_in_ram", cfg.cache_ngram_in_ram)

        diag = config_data.get("diagnostics", {})
        cfg.diagnostics_max_duration_minutes = diag.get("max_duration_minutes", cfg.diagnostics_max_duration_minutes)
        cfg.diagnostics_sampling_interval_seconds = diag.get("sampling_interval_seconds", cfg.diagnostics_sampling_interval_seconds)

        api = config_data.get("api", {})
        cfg.api_port = api.get("port", cfg.api_port)
        cfg.api_bind = api.get("bind", cfg.api_bind)
        cfg.api_access_log = api.get("access_log", cfg.api_access_log)
        cfg.api_workers = api.get("workers", cfg.api_workers)

        log = config_data.get("logging", {})
        cfg.logging_level = log.get("level", cfg.logging_level)
        cfg.logging_bounded_queue_size = log.get("bounded_queue_size", cfg.logging_bounded_queue_size)
        cfg.logging_bounded_queue_bytes = log.get("bounded_queue_bytes", cfg.logging_bounded_queue_bytes)

        # The output cap may sit at or above the configured total frame: an
        # omitted request limit then clamps to the remaining frame, and an
        # explicit limit is validated against both bounds per request.
        if not all(math.isfinite(n) for n in (cfg.generation_temperature, cfg.generation_top_p,
                                               cfg.generation_repetition_penalty)):
            raise ValueError("Non-finite sampling parameters")
        if cfg.cache_ngram_in_ram and not supports_ngram_ram():
            cfg.cache_ngram_in_ram = False
        self._validate_mtp(cfg)
        return cfg

    def _validate_mtp(self, cfg: RuntimeConfig) -> None:
        for variant, mtp in cfg.generation_mtp_by_variant.items():
            profile = self._profiles.get(variant)
            if profile and profile.status == ProfileStatus.VERIFIED:
                if not profile.mtp and mtp != "off":
                    raise ValueError(f"CONFIG_INVALID: variant {variant} does not support MTP")
            elif profile and profile.status == ProfileStatus.PENDING_VERIFICATION:
                if mtp == "on":
                    cfg.generation_mtp_by_variant[variant] = "request_fallback"

    def prepare(self, patch: Dict[str, Any], expected_revision: int) -> Dict[str, Any]:
        if expected_revision != self._config_revision:
            return {"error": create_error_response("CONFIG_INVALID", "revision_mismatch", {"expected": self._config_revision, "got": expected_revision})}

        if not isinstance(patch, dict):
            return {"error": create_error_response("CONFIG_INVALID", "expected_object_patch", {})}
        candidate = _deep_merge(copy.deepcopy(self._current_config.to_dict()), patch)
        try:
            jsonschema.validate(instance=candidate, schema=self._schema)
        except jsonschema.ValidationError as e:
            return {"error": create_error_response("CONFIG_INVALID", "validation_failed", {"message": e.message})}

        self._config_revision += 1
        candidate_revision = self._config_revision
        restart_sections = tuple(section for section in RESTART_REQUIRED_SECTIONS if section in patch)
        apply_mode = self._determine_apply_mode(patch)

        # Store the candidate together with its revision; ``apply`` is the only
        # path that turns it into the effective config.
        self._pending_candidate = _PendingCandidate(
            revision=candidate_revision,
            config=candidate,
            restart_sections=restart_sections,
        )

        warnings = []
        for variant, mtp in candidate.get("generation", {}).get("mtp_by_variant", {}).items():
            profile = self._profiles.get(variant)
            if profile and profile.status == ProfileStatus.PENDING_VERIFICATION and mtp == "on":
                warnings.append(f"MTP 'on' for unverified variant {variant} downgraded to 'request_fallback'")

        cap = candidate["generation"]["max_tokens"]
        if candidate["context"]["max_total_tokens"] <= cap < DEFAULT_OUTPUT_CEILING:
            warnings.append(
                "generation.max_tokens is at or above context.max_total_tokens; requests without "
                "an explicit limit clamp to the remaining frame and explicit limits are validated "
                "against both bounds"
            )

        return {
            "candidate_revision": candidate_revision,
            "apply_mode": apply_mode,
            "restart_required": list(restart_sections),
            "warnings": warnings,
        }

    def apply(self, candidate_revision: int, persist: Callable[[RuntimeConfig], None] | None = None) -> Dict[str, Any]:
        pending = self._pending_candidate
        if (
            pending is None
            or candidate_revision != self._config_revision
            or pending.revision != candidate_revision
        ):
            return {"error": create_error_response("CONFIG_INVALID", "candidate_revision_mismatch", {"expected": self._config_revision, "got": candidate_revision})}

        try:
            new_config = self._apply_to_settings(copy.deepcopy(pending.config))
        except ValueError as e:
            # Invalid candidate (e.g., MTP requested for a verified variant
            # without MTP support): keep the current config and the last-good
            # snapshot, and keep the pending candidate so abort() can discard
            # it.
            return {"error": create_error_response("CONFIG_INVALID", "validation_failed", {"message": str(e)})}

        if persist is not None:
            try:
                persist(new_config)
            except OSError:
                return {"error": create_error_response("CONFIG_APPLY_FAILED", "write_failed", {})}
        self._last_good_config = copy.deepcopy(self._current_config)
        self._current_config = new_config
        self._pending_candidate = None
        return {
            "applied_revision": candidate_revision,
            "effective": new_config.to_dict(),
            "restart_required": list(pending.restart_sections),
        }

    def abort(self, candidate_revision: int) -> Dict[str, Any]:
        pending = self._pending_candidate
        if (
            pending is not None
            and candidate_revision == self._config_revision
            and pending.revision == candidate_revision
        ):
            # Discard the pending candidate and step the revision back; the
            # effective config is untouched.
            self._pending_candidate = None
            self._config_revision -= 1
        return {"ok": True}

    def _current_config_to_dict(self) -> Dict[str, Any]:
        return self._current_config.to_dict()

    def _determine_apply_mode(self, patch: Dict[str, Any]) -> str:
        if any(k in patch for k in RESTART_REQUIRED_SECTIONS):
            return "reload"
        return "immediate"


def physical_memory_bytes() -> int:
    try:
        return os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE")
    except (ValueError, OSError):
        return 0


def supports_ngram_ram(memory_bytes: int | None = None) -> bool:
    return (physical_memory_bytes() if memory_bytes is None else memory_bytes) >= 96 * (1 << 30)


def create_error_response(code: str, message_key: str, params: Dict[str, Any]) -> Dict[str, Any]:
    return {"code": code, "message_key": message_key, "params": params}
