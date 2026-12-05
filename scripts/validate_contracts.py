#!/usr/bin/env python3
"""
Validate contract files are valid JSON.
"""

import json
import sys
from pathlib import Path


def main() -> int:
    root = Path(__file__).parent.parent
    contracts = [
        "contracts/api-routes.json",
        "contracts/ipc.schema.json",
        "contracts/runtime-paths.schema.json",
        "contracts/config.schema.json",
        "contracts/error-codes.json",
    ]

    for contract in contracts:
        path = root / contract
        try:
            with open(path, "r", encoding="utf-8") as f:
                json.load(f)
            print(f"OK: {contract}")
        except json.JSONDecodeError as e:
            print(f"ERROR: {contract}: {e}")
            return 1
        except FileNotFoundError:
            print(f"ERROR: {contract}: not found")
            return 1

    print("All contract files are valid JSON")
    return 0


if __name__ == "__main__":
    sys.exit(main())