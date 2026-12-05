"""
Configuration adapter: schema validation and one-way mapping to narrow RuntimeConfig.
"""

import json
import os
from pathlib import Path
from dataclasses import dataclass, field
from typing import Dict, Any, Optional
import jsonschema

from .profiles import ProfileRegistry, ProfileStatus


@dataclass
class RuntimeConfig:
    generation_max_tokens: int = 4096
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

    context_max_total_tokens: int = 32768
    context_system_prompt_reserved: int = 4096

    cache_prefix_cache_enabled: bool = True
    cache_hot_cache_enabled: bool = True
    cache_max_prefix_entries: int = 1024
    cache_max_hot_entries: int = 256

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
            },
            "cache": {
                "prefix_cache_enabled": self.cache_prefix_cache_enabled,
                "hot_cache_enabled": self.cache_hot_cache_enabled,
                "max_prefix_entries": self.cache_max_prefix_entries,
                "max_hot_entries": self.cache_max_hot_entries,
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


DEFAULT_CONFIG = RuntimeConfig()


class ConfigAdapter:
    def __init__(self, schema_path: Path, profiles_dir: Path):
        with open(schema_path, "r", encoding="utf-8") as f:
            self._schema = json.load(f)
        self._profiles = ProfileRegistry(profiles_dir)
        self._config_revision = 0
        self._last_good_config: Optional[RuntimeConfig] = None
        self._current_config: RuntimeConfig = DEFAULT_CONFIG

    def load_and_validate(self, config_path: Path) -> RuntimeConfig:
        if not config_path.exists():
            self._current_config = DEFAULT_CONFIG
            return DEFAULT_CONFIG

        with open(config_path, "r", encoding="utf-8") as f:
            config_data = json.load(f)

        try:
            jsonschema.validate(instance=config_data, schema=self._schema)
        except jsonschema.ValidationError as e:
            raise ValueError(f"CONFIG_INVALID: {e.message}")

        self._current_config = self._apply_to_settings(config_data)
        return self._current_config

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

        cache = config_data.get("cache", {})
        cfg.cache_prefix_cache_enabled = cache.get("prefix_cache_enabled", cfg.cache_prefix_cache_enabled)
        cfg.cache_hot_cache_enabled = cache.get("hot_cache_enabled", cfg.cache_hot_cache_enabled)
        cfg.cache_max_prefix_entries = cache.get("max_prefix_entries", cfg.cache_max_prefix_entries)
        cfg.cache_max_hot_entries = cache.get("max_hot_entries", cfg.cache_max_hot_entries)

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

        candidate = {**self._current_config.to_dict(), **patch}
        try:
            jsonschema.validate(instance=candidate, schema=self._schema)
        except jsonschema.ValidationError as e:
            return {"error": create_error_response("CONFIG_INVALID", "validation_failed", {"message": e.message})}

        self._config_revision += 1
        candidate_revision = self._config_revision
        apply_mode = self._determine_apply_mode(patch)

        warnings = []
        for variant, mtp in candidate.get("generation", {}).get("mtp_by_variant", {}).items():
            profile = self._profiles.get(variant)
            if profile and profile.status == ProfileStatus.PENDING_VERIFICATION and mtp == "on":
                warnings.append(f"MTP 'on' for unverified variant {variant} downgraded to 'request_fallback'")

        return {
            "candidate_revision": candidate_revision,
            "apply_mode": apply_mode,
            "warnings": warnings,
        }

    def apply(self, candidate_revision: int) -> Dict[str, Any]:
        if candidate_revision != self._config_revision:
            return {"error": create_error_response("CONFIG_INVALID", "candidate_revision_mismatch", {})}

        self._last_good_config = RuntimeConfig(**self._current_config.__dict__)
        return {"applied_revision": candidate_revision, "effective": self._current_config.to_dict()}

    def abort(self, candidate_revision: int) -> Dict[str, Any]:
        if candidate_revision == self._config_revision:
            self._config_revision -= 1
        return {"ok": True}

    def _current_config_to_dict(self) -> Dict[str, Any]:
        return self._current_config.to_dict()

    def _determine_apply_mode(self, patch: Dict[str, Any]) -> str:
        if any(k in patch for k in ("api", "logging")):
            return "reload"
        return "immediate"


def create_error_response(code: str, message_key: str, params: Dict[str, Any]) -> Dict[str, Any]:
    return {"code": code, "message_key": message_key, "params": params}