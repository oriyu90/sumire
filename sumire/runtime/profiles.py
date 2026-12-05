"""
Model profile registry and loading.
"""

import json
from pathlib import Path
from dataclasses import dataclass
from typing import Dict, Optional, List
from enum import Enum


class ProfileStatus(Enum):
    VERIFIED = "verified"
    PENDING_VERIFICATION = "pending_verification"


@dataclass
class ModelProfile:
    variant: str
    repo: str
    revision: str
    status: ProfileStatus
    bytes: int
    architecture: str
    quantization: str
    mtp: bool
    context_limit: int
    required_files: List[str]
    hash_source: str
    notes: Optional[str] = None

    @classmethod
    def from_json(cls, data: dict) -> "ModelProfile":
        return cls(
            variant=data["variant"],
            repo=data["repo"],
            revision=data["revision"],
            status=ProfileStatus(data["status"]),
            bytes=data["bytes"],
            architecture=data["architecture"],
            quantization=data["quantization"],
            mtp=data["mtp"],
            context_limit=data["context_limit"],
            required_files=data["required_files"],
            hash_source=data["hash_source"],
            notes=data.get("notes"),
        )

    def to_json(self) -> dict:
        return {
            "variant": self.variant,
            "repo": self.repo,
            "revision": self.revision,
            "status": self.status.value,
            "bytes": self.bytes,
            "architecture": self.architecture,
            "quantization": self.quantization,
            "mtp": self.mtp,
            "context_limit": self.context_limit,
            "required_files": self.required_files,
            "hash_source": self.hash_source,
            "notes": self.notes,
        }


class ProfileRegistry:
    def __init__(self, profiles_dir: Path):
        self._profiles_dir = profiles_dir
        self._profiles: Dict[str, ModelProfile] = {}
        self._load_all()

    def _load_all(self) -> None:
        if not self._profiles_dir.exists():
            return
        for path in self._profiles_dir.glob("*.json"):
            try:
                with open(path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                profile = ModelProfile.from_json(data)
                self._profiles[profile.variant] = profile
            except Exception:
                pass

    def get(self, variant: str) -> Optional[ModelProfile]:
        return self._profiles.get(variant)

    def get_verified(self, variant: str) -> Optional[ModelProfile]:
        profile = self._profiles.get(variant)
        if profile and profile.status == ProfileStatus.VERIFIED:
            return profile
        return None

    def list_all(self) -> List[ModelProfile]:
        return list(self._profiles.values())

    def list_verified(self) -> List[ModelProfile]:
        return [p for p in self._profiles.values() if p.status == ProfileStatus.VERIFIED]

    def is_verified(self, variant: str) -> bool:
        profile = self._profiles.get(variant)
        return profile is not None and profile.status == ProfileStatus.VERIFIED