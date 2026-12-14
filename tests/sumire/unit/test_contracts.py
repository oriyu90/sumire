"""
Unit tests for contract files.
"""

import json
import unittest
from pathlib import Path

from jsonschema import Draft7Validator


class TestContracts(unittest.TestCase):
    def setUp(self):
        self.root = Path(__file__).parent.parent.parent.parent
        self.contracts_dir = self.root / "contracts"

    def test_error_codes_exists(self):
        path = self.contracts_dir / "error-codes.json"
        self.assertTrue(path.exists(), "error-codes.json should exist")
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertIsInstance(data, dict)
        self.assertGreater(len(data), 0)
        for code, messages in data.items():
            self.assertIsInstance(code, str)
            self.assertIsInstance(messages, dict)
            for lang in ["ja", "en", "zh-Hans", "zh-Hant", "pt-BR", "pt-PT"]:
                self.assertIn(lang, messages, f"Missing language {lang} for code {code}")
                self.assertIsInstance(messages[lang], str)
                self.assertGreater(len(messages[lang]), 0)

    def test_api_routes_exists(self):
        path = self.contracts_dir / "api-routes.json"
        self.assertTrue(path.exists(), "api-routes.json should exist")
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertIn("allowlist", data)
        self.assertIsInstance(data["allowlist"], list)
        self.assertEqual(len(data["allowlist"]), 6)
        expected = [
            "GET /health",
            "GET /v1/models",
            "POST /v1/chat/completions",
            "POST /v1/completions",
            "POST /v1/messages",
            "POST /v1/responses",
        ]
        self.assertEqual(data["allowlist"], expected)

    def test_ipc_schema_exists(self):
        path = self.contracts_dir / "ipc.schema.json"
        self.assertTrue(path.exists(), "ipc.schema.json should exist")
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertIn("$schema", data)
        self.assertIn("properties", data)
        self.assertIn("protocol_version", data["properties"])
        self.assertIn("kind", data["properties"])

    def test_ipc_dashboard_telemetry_requires_only_numeric_metrics(self):
        schema = json.loads((self.contracts_dir / "ipc.schema.json").read_text(encoding="utf-8"))
        validator = Draft7Validator(schema)
        event = {"protocol_version": 1, "kind": "event", "event": "telemetry.completed"}
        metrics = {"input_tokens": 10, "cached_tokens": 2, "decode_tokens": 4,
                   "prefill_seconds": 0.5, "decode_seconds": 1.0}
        validator.validate({**event, "progress": metrics})
        self.assertFalse(validator.is_valid(event))
        self.assertFalse(validator.is_valid({**event, "progress": {**metrics, "prompt": "fixture"}}))
        for field in metrics:
            with self.subTest(field=field):
                missing = {key: value for key, value in metrics.items() if key != field}
                self.assertFalse(validator.is_valid({**event, "progress": missing}))
                self.assertFalse(validator.is_valid({**event, "progress": {**metrics, field: "not a number"}}))
        validator.validate({**event, "event": "operation.progress", "progress": {"phase": "fixture"}})

    def test_runtime_paths_schema_exists(self):
        path = self.contracts_dir / "runtime-paths.schema.json"
        self.assertTrue(path.exists(), "runtime-paths.schema.json should exist")
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertIn("$schema", data)
        self.assertIn("required", data)
        required = ["root", "models_dir", "cache_dir", "logs_dir", "ownership_dir", "config_path", "package_path", "installation_id"]
        for field in required:
            self.assertIn(field, data["required"])

    def test_config_schema_exists(self):
        path = self.contracts_dir / "config.schema.json"
        self.assertTrue(path.exists(), "config.schema.json should exist")
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        self.assertIn("$schema", data)
        self.assertEqual(data.get("additionalProperties"), False)
        self.assertIn("required", data)
        required = ["generation", "admission", "context", "cache", "diagnostics", "api", "logging"]
        for field in required:
            self.assertIn(field, data["required"])


if __name__ == "__main__":
    unittest.main()