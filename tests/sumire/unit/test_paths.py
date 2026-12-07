"""
Unit tests for paths module.
"""

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch, MagicMock

import sys
sys.path.insert(0, str(Path(__file__).parent.parent.parent.parent))

from sumire.runtime.paths import SumirePaths, BootstrapError


class TestSumirePaths(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.mkdtemp()
        self.root = Path(self.temp_dir)
        self.models_dir = self.root / "Models"
        self.cache_dir = self.root / "Cache"
        self.ownership_dir = self.root / "Ownership"
        self.ownership_dir.mkdir(parents=True)
        (self.ownership_dir / "installation.json").write_text('{"id": "test"}')

        self.package_path = self.root / "package"
        (self.package_path / "contracts").mkdir(parents=True)
        (self.package_path / "contracts" / "config.schema.json").write_text("{}")
        (self.package_path / "profiles" / "models").mkdir(parents=True)

        self.config_path = self.root / "config.json"
        self.config_path.write_text('{"generation": {}}')

        self.installation_id = "12345678-1234-5678-1234-567812345678"

    def tearDown(self):
        import shutil
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_missing_env_vars_raises(self):
        with self.assertRaises(BootstrapError) as cm:
            SumirePaths.from_env()
        self.assertEqual(cm.exception.exit_code, 78)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "/nonexistent",
        "SUMIRE_CONFIG_PATH": "/tmp/config.json",
        "SUMIRE_PACKAGE_PATH": "/tmp/package",
        "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
    }, clear=True)
    def test_nonexistent_root_raises(self):
        with self.assertRaises(BootstrapError) as cm:
            SumirePaths.from_env()
        self.assertEqual(cm.exception.exit_code, 78)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_invalid_root_name_raises(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "invalid-name"
            root.mkdir()
            (root / "Ownership").mkdir()
            (root / "Ownership" / "installation.json").write_text('{}')

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": "/tmp/config.json",
                "SUMIRE_PACKAGE_PATH": "/tmp/package",
                "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
            }
            with patch.dict(os.environ, env, clear=True):
                with self.assertRaises(BootstrapError) as cm:
                    SumirePaths.from_env()
                self.assertEqual(cm.exception.exit_code, 78)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_missing_installation_marker_raises(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "sumire"
            root.mkdir()
            (root / "Ownership").mkdir()

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": "/tmp/config.json",
                "SUMIRE_PACKAGE_PATH": "/tmp/package",
                "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
            }
            with patch.dict(os.environ, env, clear=True):
                with self.assertRaises(BootstrapError) as cm:
                    SumirePaths.from_env()
                self.assertEqual(cm.exception.exit_code, 78)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_valid_paths(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "sumire"
            root.mkdir()
            (root / "Models").mkdir()
            (root / "Cache").mkdir()
            (root / "Ownership").mkdir()
            (root / "Ownership" / "installation.json").write_text('{"id": "test"}')
            package = root / "package"
            (package / "contracts").mkdir(parents=True)
            (package / "contracts" / "config.schema.json").write_text("{}")
            (package / "profiles" / "models").mkdir(parents=True)
            config = root / "config.json"
            config.write_text('{"generation": {}}')

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": str(config),
                "SUMIRE_PACKAGE_PATH": str(package),
                "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
            }
            with patch.dict(os.environ, env, clear=True):
                paths = SumirePaths.from_env()
                self.assertEqual(paths.root, root.resolve())
                self.assertEqual(paths.models_dir, (root / "Models").resolve())
                self.assertEqual(paths.cache_dir, (root / "Cache").resolve())
                self.assertEqual(paths.ownership_dir, (root / "Ownership").resolve())
                self.assertEqual(paths.config_path.resolve(), config.resolve())
                self.assertEqual(paths.package_path.resolve(), package.resolve())
                self.assertEqual(str(paths.installation_id), "12345678-1234-5678-1234-567812345678")
                self.assertTrue(str(package.resolve()) in sys.path)
                selected = Path(td) / "外部フォルダ" / "sumire-models"
                with patch.dict(os.environ, {"SUMIRE_MODELS_DIR": str(selected)}):
                    self.assertEqual(SumirePaths.from_env().models_dir, selected)
                with patch.dict(os.environ, {"SUMIRE_MODELS_DIR": "relative/path"}):
                    with self.assertRaisesRegex(BootstrapError, "must be absolute"):
                        SumirePaths.from_env()

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_sumire_dev_root_name(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "sumire-dev"
            root.mkdir()
            (root / "Models").mkdir()
            (root / "Cache").mkdir()
            (root / "Ownership").mkdir()
            (root / "Ownership" / "installation.json").write_text('{"id": "test"}')
            package = root / "package"
            (package / "contracts").mkdir(parents=True)
            (package / "contracts" / "config.schema.json").write_text("{}")
            (package / "profiles" / "models").mkdir(parents=True)
            config = root / "config.json"
            config.write_text('{"generation": {}}')

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": str(config),
                "SUMIRE_PACKAGE_PATH": str(package),
                "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
            }
            with patch.dict(os.environ, env, clear=True):
                paths = SumirePaths.from_env()
                self.assertEqual(paths.root.name, "sumire-dev")

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_invalid_uuid_raises(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "sumire"
            root.mkdir()
            (root / "Models").mkdir()
            (root / "Cache").mkdir()
            (root / "Ownership").mkdir()
            (root / "Ownership" / "installation.json").write_text('{"id": "test"}')
            package = root / "package"
            (package / "contracts").mkdir(parents=True)
            (package / "contracts" / "config.schema.json").write_text("{}")
            (package / "profiles" / "models").mkdir(parents=True)
            config = root / "config.json"
            config.write_text('{"generation": {}}')

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": str(config),
                "SUMIRE_PACKAGE_PATH": str(package),
                "SUMIRE_INSTALLATION_ID": "not-a-uuid",
            }
            with patch.dict(os.environ, env, clear=True):
                with self.assertRaises(BootstrapError) as cm:
                    SumirePaths.from_env()
                self.assertEqual(cm.exception.exit_code, 78)

    @patch.dict(os.environ, {
        "SUMIRE_IPC_FD": "3",
        "SUMIRE_ROOT": "",
        "SUMIRE_CONFIG_PATH": "",
        "SUMIRE_PACKAGE_PATH": "",
        "SUMIRE_INSTALLATION_ID": "",
    }, clear=True)
    def test_hf_env_vars_set(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "sumire"
            root.mkdir()
            (root / "Models").mkdir()
            (root / "Cache").mkdir()
            (root / "Ownership").mkdir()
            (root / "Ownership" / "installation.json").write_text('{"id": "test"}')
            package = root / "package"
            (package / "contracts").mkdir(parents=True)
            (package / "contracts" / "config.schema.json").write_text("{}")
            (package / "profiles" / "models").mkdir(parents=True)
            config = root / "config.json"
            config.write_text('{"generation": {}}')

            env = {
                "SUMIRE_IPC_FD": "3",
                "SUMIRE_ROOT": str(root),
                "SUMIRE_CONFIG_PATH": str(config),
                "SUMIRE_PACKAGE_PATH": str(package),
                "SUMIRE_INSTALLATION_ID": "12345678-1234-5678-1234-567812345678",
            }
            with patch.dict(os.environ, env, clear=True):
                SumirePaths.from_env()
                self.assertEqual(os.environ.get("HF_HUB_DISABLE_TELEMETRY"), "1")
                self.assertEqual(os.environ.get("HF_HUB_DISABLE_PROGRESS_BARS"), "1")
                self.assertEqual(os.environ.get("TOKENIZERS_PARALLELISM"), "false")


if __name__ == "__main__":
    unittest.main()