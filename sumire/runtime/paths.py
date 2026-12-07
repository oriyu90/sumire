"""
Path resolution and validation for Sumire runtime.
"""

import os
import sys
import json
import uuid
from pathlib import Path
from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class SumirePaths:
    root: Path
    models_dir: Path
    cache_dir: Path
    logs_dir: Path
    ownership_dir: Path
    contracts_dir: Path
    profiles_dir: Path
    config_path: Path
    package_path: Path
    installation_id: uuid.UUID

    @classmethod
    def from_env(cls) -> "SumirePaths":
        ipc_fd = os.environ.get("SUMIRE_IPC_FD", "3")
        try:
            int(ipc_fd)
        except ValueError:
            raise BootstrapError("SUMIRE_IPC_FD must be an integer")

        root_str = os.environ.get("SUMIRE_ROOT")
        if not root_str:
            raise BootstrapError("SUMIRE_ROOT not set")
        root = Path(root_str).resolve()
        if not root.exists():
            raise BootstrapError(f"SUMIRE_ROOT does not exist: {root}")
        if root.name not in ("sumire", "sumire-dev"):
            raise BootstrapError(f"SUMIRE_ROOT must end with 'sumire' or 'sumire-dev', got: {root.name}")

        marker = root / "Ownership" / "installation.json"
        if not marker.exists():
            raise BootstrapError(f"Installation marker not found: {marker}")

        config_path_str = os.environ.get("SUMIRE_CONFIG_PATH")
        if not config_path_str:
            raise BootstrapError("SUMIRE_CONFIG_PATH not set")
        config_path = Path(config_path_str)
        if not config_path.is_absolute():
            config_path = (root / config_path_str).resolve()

        package_path_str = os.environ.get("SUMIRE_PACKAGE_PATH")
        if not package_path_str:
            raise BootstrapError("SUMIRE_PACKAGE_PATH not set")
        package_path = Path(package_path_str).resolve()
        if not package_path.exists():
            raise BootstrapError(f"SUMIRE_PACKAGE_PATH does not exist: {package_path}")

        installation_id_str = os.environ.get("SUMIRE_INSTALLATION_ID")
        if not installation_id_str:
            raise BootstrapError("SUMIRE_INSTALLATION_ID not set")
        try:
            installation_id = uuid.UUID(installation_id_str)
        except ValueError:
            raise BootstrapError(f"SUMIRE_INSTALLATION_ID is not a valid UUID: {installation_id_str}")

        sys.path.insert(0, str(package_path))

        os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
        os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
        os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

        logs_dir = root / "Logs" / "Events"
        logs_dir.mkdir(parents=True, exist_ok=True)

        contracts_dir = Path(
            os.environ.get("SUMIRE_CONTRACTS_DIR", str(package_path / "contracts"))
        ).resolve()
        profiles_dir = Path(
            os.environ.get("SUMIRE_PROFILES_DIR", str(package_path / "profiles"))
        ).resolve()
        schema_path = contracts_dir / "config.schema.json"
        if not schema_path.exists():
            raise BootstrapError(f"Config schema not found: {schema_path}")
        if not (profiles_dir / "models").is_dir():
            raise BootstrapError(f"Model profiles not found: {profiles_dir / 'models'}")

        models_dir = Path(os.environ.get("SUMIRE_MODELS_DIR") or root / "Models")
        if not models_dir.is_absolute():
            raise BootstrapError("SUMIRE_MODELS_DIR must be absolute")

        return cls(
            root=root,
            models_dir=models_dir,
            cache_dir=root / "Cache",
            logs_dir=logs_dir,
            ownership_dir=root / "Ownership",
            contracts_dir=contracts_dir,
            profiles_dir=profiles_dir,
            config_path=config_path,
            package_path=package_path,
            installation_id=installation_id,
        )


class BootstrapError(Exception):
    def __init__(self, message: str, exit_code: int = 78):
        super().__init__(message)
        self.exit_code = exit_code