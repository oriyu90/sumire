"""
Unit tests for sumire.runtime.config_adapter (ConfigAdapter prepare/apply/abort).

Covers the R1-R5 requirements: candidate storage and apply reflection, deep
merge of nested sections, revision mismatch, schema-violation and MTP
conversion failures with fail-keep semantics, abort/revision semantics,
restart_required flags for api/logging, empty-patch no-ops, DEFAULT_CONFIG
isolation, and load_and_validate baseline reset.
"""

import json
import shutil
import tempfile
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))

from sumire.runtime.config_adapter import (
    ConfigAdapter,
    RuntimeConfig,
    DEFAULT_CONFIG,
    RESTART_REQUIRED_SECTIONS,
)


PROFILE_VERIFIED_NO_MTP = {
    "variant": "nomtp-verified",
    "repo": "studio-rizi/fake-model",
    "revision": "aaaa1111",
    "status": "verified",
    "bytes": 1024,
    "architecture": "qwen4_moe",
    "quantization": "oQ4e",
    "mtp": False,
    "context_limit": 32768,
    "required_files": ["config.json"],
    "hash_source": "hf_hub",
}

PROFILE_PENDING_MTP = {
    "variant": "pend-mtp",
    "repo": "studio-rizi/fake-model-2",
    "revision": "bbbb2222",
    "status": "pending_verification",
    "bytes": 2048,
    "architecture": "qwen4_moe",
    "quantization": "oQ4e-mtp",
    "mtp": True,
    "context_limit": 32768,
    "required_files": ["config.json"],
    "hash_source": "hf_hub",
}


class TestConfigAdapter(unittest.TestCase):
    def setUp(self):
        self.repo_root = Path(__file__).resolve().parents[3]
        self.schema_path = self.repo_root / "contracts" / "config.schema.json"
        self.tmp_dir = Path(tempfile.mkdtemp())
        self.profiles_dir = self.tmp_dir / "profiles" / "models"
        self.profiles_dir.mkdir(parents=True)

    def tearDown(self):
        shutil.rmtree(self.tmp_dir, ignore_errors=True)

    def _adapter(self, *profiles):
        """Build a ConfigAdapter against the real contract schema.

        Profile JSON files are written first so ProfileRegistry picks them up
        during __init__.
        """
        for profile in profiles:
            (self.profiles_dir / f"{profile['variant']}.json").write_text(
                json.dumps(profile), encoding="utf-8"
            )
        return ConfigAdapter(self.schema_path, self.profiles_dir)

    # R1/R2: prepare stores the candidate; apply reflects the values.

    def test_persistence_failure_keeps_effective_configuration(self):
        adapter = self._adapter()
        revision = adapter.prepare({"generation": {"max_tokens": 8}}, 0)["candidate_revision"]

        def fail(_):
            raise OSError("simulated write error")

        self.assertEqual(adapter.apply(revision, persist=fail)["error"]["code"], "CONFIG_APPLY_FAILED")
        self.assertEqual(adapter.current_config.generation_max_tokens, 1_048_575)
        self.assertEqual(adapter.apply(revision)["effective"]["generation"]["max_tokens"], 8)

    def test_prepare_stores_candidate_and_apply_reflects_values(self):
        adapter = self._adapter()
        before = adapter.current_config.to_dict()

        prepared = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        self.assertEqual(prepared["candidate_revision"], 1)
        self.assertEqual(prepared["apply_mode"], "immediate")
        self.assertEqual(prepared["warnings"], [])
        # prepare alone must not change the effective config.
        self.assertEqual(adapter.current_config.to_dict(), before)

        applied = adapter.apply(1)
        self.assertEqual(applied["applied_revision"], 1)
        self.assertEqual(applied["effective"]["generation"]["max_tokens"], 8192)
        # Sibling keys survive the one-key patch (deep merge).
        self.assertEqual(applied["effective"]["generation"]["temperature"], 0.7)
        # The effective config object really changed.
        self.assertEqual(adapter.current_config.generation_max_tokens, 8192)
        self.assertEqual(adapter._config_revision, 1)
        self.assertIsNone(adapter._pending_candidate)

    def test_apply_rejects_stale_candidate_latest_wins(self):
        adapter = self._adapter()
        adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        second = adapter.prepare({"generation": {"max_tokens": 16384}}, expected_revision=1)
        self.assertEqual(second["candidate_revision"], 2)

        stale = adapter.apply(1)
        self.assertIn("error", stale)
        self.assertEqual(stale["error"]["code"], "CONFIG_INVALID")
        self.assertEqual(stale["error"]["message_key"], "candidate_revision_mismatch")
        # Fail keeps the current config.
        self.assertEqual(adapter.current_config.generation_max_tokens, 1_048_575)

        latest = adapter.apply(2)
        self.assertEqual(latest["applied_revision"], 2)
        self.assertEqual(latest["effective"]["generation"]["max_tokens"], 16384)

    def test_prepare_revision_mismatch(self):
        adapter = self._adapter()
        result = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=7)
        self.assertEqual(result["error"]["code"], "CONFIG_INVALID")
        self.assertEqual(result["error"]["message_key"], "revision_mismatch")
        self.assertEqual(result["error"]["params"], {"expected": 0, "got": 7})
        self.assertIsNone(adapter._pending_candidate)
        self.assertEqual(adapter._config_revision, 0)

    def test_deep_merge_preserves_sibling_keys_and_replaces_lists(self):
        adapter = self._adapter()
        # Baseline with sibling state inside generation.
        first = adapter.prepare(
            {
                "generation": {
                    "stop_sequences": ["<old>"],
                    "mtp_by_variant": {"alpha": "off"},
                }
            },
            expected_revision=0,
        )
        adapter.apply(first["candidate_revision"])

        patch = {
            "generation": {
                "max_tokens": 8192,
                "mtp_by_variant": {"beta": "on"},
                "stop_sequences": ["<new>"],
            }
        }
        patch_copy = json.loads(json.dumps(patch))
        second = adapter.prepare(patch, expected_revision=1)
        # The caller's patch must not be mutated.
        self.assertEqual(patch, patch_copy)

        applied = adapter.apply(second["candidate_revision"])
        gen = applied["effective"]["generation"]
        self.assertEqual(gen["max_tokens"], 8192)
        # Untouched scalars survive.
        self.assertEqual(gen["temperature"], 0.7)
        self.assertEqual(gen["top_k"], 50)
        # Nested dict merges key-by-key.
        self.assertEqual(gen["mtp_by_variant"], {"alpha": "off", "beta": "on"})
        # Lists are replaced, not concatenated.
        self.assertEqual(gen["stop_sequences"], ["<new>"])
        # Other sections keep their values.
        self.assertEqual(applied["effective"]["context"]["system_prompt_reserved"], 4096)
        self.assertEqual(applied["effective"]["admission"]["max_active_requests"], 1)

    def test_schema_violation_rejected_without_storing_candidate(self):
        adapter = self._adapter()
        bad = adapter.prepare({"generation": {"max_tokens": 1_048_576}}, expected_revision=0)
        self.assertEqual(bad["error"]["code"], "CONFIG_INVALID")
        self.assertEqual(bad["error"]["message_key"], "validation_failed")
        self.assertIsNone(adapter._pending_candidate)

        unknown = adapter.prepare({"bogus_section": {}}, expected_revision=0)
        self.assertEqual(unknown["error"]["message_key"], "validation_failed")

        # The revision did not advance; a valid prepare still works from 0.
        good = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        self.assertEqual(good["candidate_revision"], 1)

    # R2: apply-time conversion failure keeps current and last-good (fail-keep).

    def test_apply_mtp_failure_keeps_current_and_pending_candidate(self):
        adapter = self._adapter(PROFILE_VERIFIED_NO_MTP)
        prepared = adapter.prepare({"generation": {"mtp_by_variant": {"nomtp-verified": "on"}}}, expected_revision=0)
        self.assertEqual(prepared["candidate_revision"], 1)

        applied = adapter.apply(1)
        self.assertIn("error", applied)
        self.assertEqual(applied["error"]["code"], "CONFIG_INVALID")
        self.assertEqual(applied["error"]["message_key"], "validation_failed")
        self.assertIn("does not support MTP", applied["error"]["params"]["message"])
        # Fail keeps: current unchanged, no last-good snapshot yet.
        self.assertEqual(adapter.current_config.generation_mtp_by_variant, {})
        self.assertIsNone(adapter._last_good_config)
        # The pending candidate is kept so abort() can discard it.
        self.assertIsNotNone(adapter._pending_candidate)

        aborted = adapter.abort(1)
        self.assertEqual(aborted, {"ok": True})
        self.assertIsNone(adapter._pending_candidate)

        # Revision stepped back: prepare from 0 succeeds again.
        again = adapter.prepare({"generation": {"mtp_by_variant": {"nomtp-verified": "off"}}}, expected_revision=0)
        self.assertEqual(again["candidate_revision"], 1)
        applied2 = adapter.apply(1)
        self.assertEqual(applied2["effective"]["generation"]["mtp_by_variant"], {"nomtp-verified": "off"})

    def test_pending_variant_mtp_downgraded_with_warning(self):
        adapter = self._adapter(PROFILE_PENDING_MTP)
        prepared = adapter.prepare({"generation": {"mtp_by_variant": {"pend-mtp": "on"}}}, expected_revision=0)
        self.assertEqual(len(prepared["warnings"]), 1)
        self.assertIn("pend-mtp", prepared["warnings"][0])
        self.assertIn("request_fallback", prepared["warnings"][0])

        applied = adapter.apply(1)
        self.assertEqual(applied["effective"]["generation"]["mtp_by_variant"], {"pend-mtp": "request_fallback"})

    def test_last_good_config_records_previous_effective_config(self):
        adapter = self._adapter()
        initial = adapter.current_config.to_dict()

        first = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        adapter.apply(first["candidate_revision"])
        self.assertIsNotNone(adapter._last_good_config)
        self.assertEqual(adapter._last_good_config.to_dict(), initial)

        second = adapter.prepare({"admission": {"max_active_requests": 4}}, expected_revision=1)
        adapter.apply(second["candidate_revision"])
        # Last-good now holds the config effective before the second apply.
        self.assertEqual(adapter._last_good_config.generation_max_tokens, 8192)
        self.assertEqual(adapter._last_good_config.admission_max_active_requests, 1)

    # R3: abort discards the pending candidate and keeps the current config.

    def test_abort_discards_candidate_and_preserves_current(self):
        adapter = self._adapter()
        before = adapter.current_config.to_dict()

        prepared = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        aborted = adapter.abort(prepared["candidate_revision"])
        self.assertEqual(aborted, {"ok": True})
        self.assertEqual(adapter.current_config.to_dict(), before)
        self.assertIsNone(adapter._pending_candidate)

        # Revision stepped back: prepare from 0 succeeds and yields 1 again.
        again = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        self.assertEqual(again["candidate_revision"], 1)

    def test_abort_lenient_for_stale_applied_and_unknown_revisions(self):
        adapter = self._adapter()

        # Stale revision while a candidate is pending: no-op, candidate kept.
        prepared = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        self.assertEqual(adapter.abort(0), {"ok": True})
        self.assertIsNotNone(adapter._pending_candidate)
        self.assertEqual(adapter._config_revision, 1)

        # Apply it, then abort the applied revision: no-op (already consumed).
        adapter.apply(prepared["candidate_revision"])
        self.assertEqual(adapter.abort(1), {"ok": True})
        self.assertEqual(adapter._config_revision, 1)
        self.assertEqual(adapter.current_config.generation_max_tokens, 8192)

        # Unknown revision: no-op.
        self.assertEqual(adapter.abort(99), {"ok": True})

    # R4: restart_required flags the startup-bound sections.

    def test_restart_required_flags_api_and_logging(self):
        adapter = self._adapter()
        prepared = adapter.prepare({"api": {"port": 9000}, "logging": {"level": "DEBUG"}}, expected_revision=0)
        self.assertEqual(prepared["apply_mode"], "reload")
        self.assertEqual(prepared["restart_required"], ["api", "logging"])

        applied = adapter.apply(prepared["candidate_revision"])
        self.assertEqual(applied["restart_required"], ["api", "logging"])
        # The values are accepted and reflected even though they need a restart.
        self.assertEqual(applied["effective"]["api"]["port"], 9000)
        self.assertEqual(applied["effective"]["logging"]["level"], "DEBUG")

        # A generation-only patch stays immediate with no restart flag.
        prepared2 = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=1)
        self.assertEqual(prepared2["apply_mode"], "immediate")
        self.assertEqual(prepared2["restart_required"], [])
        applied2 = adapter.apply(prepared2["candidate_revision"])
        self.assertEqual(applied2["restart_required"], [])

    def test_restart_required_sections_match_contract(self):
        self.assertEqual(RESTART_REQUIRED_SECTIONS, ("api", "cache", "logging"))
        prepared = self._adapter().prepare({"cache": {"ssd_cache_enabled": True}}, expected_revision=0)
        self.assertEqual(prepared["restart_required"], ["cache"])

    def test_startup_setup_overrides_are_validated_and_not_persisted(self):
        adapter = self._adapter()
        config = adapter.load_startup_overrides(json.dumps({
            "generation": {"temperature": 0.25, "top_k": 20},
            "context": {"prefill_step_size": 512},
            "cache": {"hot_cache_mib": 512, "max_hot_entries": 2, "ssd_cache_enabled": True, "max_ssd_entries": 3},
            "admission": {"max_active_requests": 2, "max_waiting_requests": 0},
        }))
        self.assertEqual((config.generation_temperature, config.generation_top_k), (0.25, 20))
        self.assertEqual(config.context_prefill_step_size, 512)
        self.assertEqual(config.cache_hot_cache_mib, 512)
        self.assertEqual(config.cache_max_hot_entries, 2)
        self.assertEqual(config.cache_max_ssd_entries, 3)
        self.assertEqual(config.to_dict()["cache"]["max_ssd_entries"], 3)
        self.assertTrue(config.cache_ssd_cache_enabled)
        self.assertEqual((config.admission_max_active_requests, config.admission_max_waiting_requests), (2, 0))
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"context":{"prefill_step_size":1}}')
        # A cap at or above the total frame is accepted now; the implicit
        # budget clamps per request (see TestImplicitOutputBudget).
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"context":{"max_total_tokens":262143}}')
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"api":{"bind":"0.0.0.0"}}')
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"cache":{"max_ssd_entries":65537}}')
        self.assertIs(adapter.current_config, config)

    def test_qwen4_context_range_applies_to_setup_and_persisted_config(self):
        adapter = self._adapter()
        self.assertEqual(adapter.current_config.context_max_total_tokens, 262_144)
        config = adapter.load_startup_overrides('{"context":{"max_total_tokens":1048576}}')
        self.assertEqual(config.context_max_total_tokens, 1_048_576)
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"context":{"max_total_tokens":1048577}}')
        with self.assertRaises(ValueError):
            adapter.load_startup_overrides('{"context":{"max_total_tokens":262143}}')
        # Apply-time conversion still fails (non-finite sampling); the former
        # cap-vs-frame rejection became a prepare warning instead.
        revision = adapter.prepare({"generation": {"temperature": float("nan")}}, 0)["candidate_revision"]
        self.assertEqual(adapter.apply(revision)["error"]["code"], "CONFIG_INVALID")
        self.assertIs(adapter.current_config, config)
        old = config.to_dict()
        old["context"]["max_total_tokens"] = 131_072
        config_file = self.tmp_dir / "old.json"
        config_file.write_text(json.dumps(old), encoding="utf-8")
        self.assertEqual(adapter.load_and_validate(config_file).context_max_total_tokens, 262_144)
        self.assertEqual(json.loads(config_file.read_text())["context"]["max_total_tokens"], 131_072)
        invalid = adapter.prepare({"context": {"max_total_tokens": 262_143}}, 0)
        self.assertEqual(invalid["error"]["code"], "CONFIG_INVALID")

    def test_legacy_output_defaults_are_migrated_but_new_custom_limits_persist(self):
        adapter = self._adapter()
        self.assertEqual(DEFAULT_CONFIG.generation_max_tokens, 1_048_575)
        self.assertEqual(adapter.current_config.generation_max_tokens, 1_048_575)

        saved = adapter.current_config.to_dict()
        config_file = self.tmp_dir / "saved.json"
        for old in (4_096, 131_072, 8_192):
            saved["generation"]["max_tokens"] = old
            config_file.write_text(json.dumps(saved), encoding="utf-8")
            expected = old if old == 8_192 else 1_048_575
            self.assertEqual(adapter.load_and_validate(config_file).generation_max_tokens, expected)
            self.assertEqual(json.loads(config_file.read_text())["generation"]["max_tokens"], old)

        prepared = adapter.prepare({"generation": {"max_tokens": 4_096}}, 0)
        adapter.apply(prepared["candidate_revision"], persist=lambda cfg: config_file.write_text(
            json.dumps(cfg.to_persisted_dict()), encoding="utf-8"))
        self.assertEqual(adapter.load_and_validate(config_file).generation_max_tokens, 4_096)

    def test_output_cap_schema_accepts_up_to_1048575(self):
        adapter = self._adapter()
        prepared = adapter.prepare(
            {"generation": {"max_tokens": 1_048_575}, "context": {"max_total_tokens": 1_048_576}},
            expected_revision=0,
        )
        self.assertEqual(prepared["candidate_revision"], 1)
        applied = adapter.apply(1)
        self.assertEqual(applied["effective"]["generation"]["max_tokens"], 1_048_575)

        over = adapter.prepare({"generation": {"max_tokens": 1_048_576}}, expected_revision=1)
        self.assertEqual(over["error"]["message_key"], "validation_failed")

    def test_cap_at_or_above_total_frame_warns_but_applies(self):
        adapter = self._adapter()
        prepared = adapter.prepare(
            {"generation": {"max_tokens": 524_288}, "context": {"max_total_tokens": 262_144}},
            expected_revision=0,
        )
        self.assertEqual(len(prepared["warnings"]), 1)
        self.assertIn("clamp", prepared["warnings"][0])

        applied = adapter.apply(prepared["candidate_revision"])
        self.assertEqual(applied["effective"]["generation"]["max_tokens"], 524_288)
        self.assertEqual(applied["effective"]["context"]["max_total_tokens"], 262_144)

        # Equality warns as well and still applies; the effective budget is
        # resolved per request against the remaining frame.
        prepared2 = adapter.prepare(
            {"generation": {"max_tokens": 262_144}, "context": {"max_total_tokens": 262_144}},
            expected_revision=1,
        )
        self.assertEqual(len(prepared2["warnings"]), 1)
        applied2 = adapter.apply(2)
        self.assertEqual(applied2["effective"]["generation"]["max_tokens"], 262_144)

    def test_ngram_threshold(self):
        from sumire.runtime.config_adapter import supports_ngram_ram
        self.assertFalse(supports_ngram_ram((96 << 30) - 1))
        self.assertTrue(supports_ngram_ram(96 << 30))

    # R5: empty patches and existing call shapes stay harmless.

    def test_empty_patch_prepare_and_apply_are_harmless(self):
        adapter = self._adapter()
        before = adapter.current_config.to_dict()

        prepared = adapter.prepare({}, expected_revision=0)
        self.assertEqual(prepared["candidate_revision"], 1)
        self.assertEqual(prepared["apply_mode"], "immediate")
        self.assertEqual(prepared["restart_required"], [])

        applied = adapter.apply(1)
        self.assertEqual(applied["applied_revision"], 1)
        self.assertEqual(applied["effective"], before)
        self.assertEqual(applied["restart_required"], [])

        # A second empty cycle from the new revision also works.
        prepared2 = adapter.prepare({}, expected_revision=1)
        self.assertEqual(prepared2["candidate_revision"], 2)
        applied2 = adapter.apply(2)
        self.assertEqual(applied2["effective"], before)

    def test_default_config_is_not_mutated_by_apply(self):
        adapter = self._adapter()
        prepared = adapter.prepare({"generation": {"max_tokens": 8192}, "api": {"port": 9000}}, expected_revision=0)
        adapter.apply(prepared["candidate_revision"])

        # The module-level shared default stays pristine...
        self.assertEqual(DEFAULT_CONFIG.generation_max_tokens, 1_048_575)
        self.assertEqual(DEFAULT_CONFIG.api_port, 8124)
        # ...so a second adapter starts from clean defaults.
        other = self._adapter()
        self.assertEqual(other.current_config.to_dict(), RuntimeConfig().to_dict())

    def test_load_and_validate_resets_baseline(self):
        adapter = self._adapter()
        config_data = DEFAULT_CONFIG.to_dict()
        config_path = self.tmp_dir / "config.json"
        config_path.write_text(json.dumps(config_data), encoding="utf-8")

        # Dirty the adapter with a pending candidate first.
        adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)

        loaded = adapter.load_and_validate(config_path)
        self.assertEqual(loaded.to_dict(), config_data)
        self.assertIsNone(adapter._pending_candidate)
        self.assertEqual(adapter._config_revision, 0)

        # Invalid file raises ValueError and keeps the previous baseline.
        bad_path = self.tmp_dir / "bad.json"
        bad_path.write_text('{"generation": {"max_tokens": 1_048_576}}', encoding="utf-8")
        with self.assertRaises(ValueError):
            adapter.load_and_validate(bad_path)

        # Missing file falls back to DEFAULT_CONFIG and resets the baseline.
        missing = adapter.load_and_validate(self.tmp_dir / "missing.json")
        self.assertIs(missing, DEFAULT_CONFIG)
        self.assertEqual(adapter._config_revision, 0)

    def test_response_shapes_are_backward_compatible(self):
        adapter = self._adapter()
        prepared = adapter.prepare({"generation": {"max_tokens": 8192}}, expected_revision=0)
        self.assertEqual(
            set(prepared.keys()),
            {"candidate_revision", "apply_mode", "restart_required", "warnings"},
        )

        error = adapter.apply(5)
        self.assertEqual(set(error.keys()), {"error"})
        self.assertEqual(set(error["error"].keys()), {"code", "message_key", "params"})
        self.assertEqual(error["error"]["code"], "CONFIG_INVALID")

        applied = adapter.apply(1)
        self.assertEqual(
            set(applied.keys()),
            {"applied_revision", "effective", "restart_required"},
        )


if __name__ == "__main__":
    unittest.main()
