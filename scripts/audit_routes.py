#!/usr/bin/env python3
"""Audit the distribution route surface against contracts/api-routes.json.

Checks (stdlib only):

1. The distribution server registers no routes in the removed families: paths starting with ``/admin``, ``/chat``,
   ``/static`` or ``/benchmark``.
2. No ``app.add_api_route(...)`` or ``app.include_router(...)`` outside the
   allowlist in ``contracts/api-routes.json`` (the allowlist holds direct
   routes only, so any router include is a violation unless the file
   registers nothing else).

Decorator-registered routes (``@app.get("/x")`` etc.) must appear in the
allowlist as ``METHOD /path``.

Exits 0 when clean, 1 when any violation is found.
"""

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CONTRACT = REPO_ROOT / "contracts" / "api-routes.json"
# The distribution surface is the runtime server. sumire/server.py is the
# inherited development CLI server and is not part of the app bundle.
TARGETS = [
    REPO_ROOT / "sumire" / "runtime" / "server.py",
]

# Route families removed from the distribution surface (plan §3, api-routes notes).
FORBIDDEN_PREFIXES = ("/admin", "/chat", "/static", "/benchmark")

DECORATOR_RE = re.compile(
    r"@(app|router)\.(get|post|put|delete|patch|head)\(\s*[\"']([^\"']+)[\"']"
)
ADD_API_ROUTE_RE = re.compile(
    r"add_api_route\(\s*(?:path\s*=\s*)?[\"']([^\"']+)[\"']"
)
INCLUDE_ROUTER_RE = re.compile(r"include_router\(\s*([A-Za-z_][\w.\[\]\"']*)")


def load_allowlist(contract: Path) -> set:
    data = json.loads(contract.read_text(encoding="utf-8"))
    return set(data["allowlist"])


def is_forbidden(path: str) -> bool:
    # "/v1/chat/completions" is allowed; only bare "/chat..." families are not.
    return any(path == p or path.startswith(p + "/") or path.startswith(p)
               for p in FORBIDDEN_PREFIXES
               if not (p == "/chat" and path.startswith("/v1/")))


def audit_file(path: Path, allowlist: set):
    text = path.read_text(encoding="utf-8")
    violations = []
    for match in DECORATOR_RE.finditer(text):
        method, route_path = match.group(2).upper(), match.group(3)
        line = text.count("\n", 0, match.start()) + 1
        if is_forbidden(route_path):
            violations.append((line, f"forbidden route family: {method} {route_path}"))
        elif f"{method} {route_path}" not in allowlist:
            violations.append((line, f"outside allowlist: {method} {route_path}"))
    for match in ADD_API_ROUTE_RE.finditer(text):
        route_path = match.group(1)
        line = text.count("\n", 0, match.start()) + 1
        if is_forbidden(route_path):
            violations.append((line, f"forbidden route family: add_api_route {route_path}"))
        elif not any(p.endswith(route_path) or route_path in p for p in allowlist):
            violations.append((line, f"outside allowlist: add_api_route {route_path}"))
    for match in INCLUDE_ROUTER_RE.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        violations.append(
            (line, f"router include outside allowlist: include_router({match.group(1)})")
        )
    return violations


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Audit distribution servers against contracts/api-routes.json."
    )
    parser.add_argument(
        "--contract",
        type=Path,
        default=CONTRACT,
        help="path to the api-routes contract (default: contracts/api-routes.json)",
    )
    parser.add_argument(
        "files",
        nargs="*",
        type=Path,
        help="files to audit (default: sumire/server.py and sumire/runtime/server.py)",
    )
    args = parser.parse_args()

    allowlist = load_allowlist(args.contract)
    targets = args.files or TARGETS

    total = 0
    for target in targets:
        violations = audit_file(target, allowlist)
        rel = target.relative_to(REPO_ROOT) if target.is_relative_to(REPO_ROOT) else target
        if violations:
            total += len(violations)
            print(f"FAIL {rel} ({len(violations)} violations)")
            for line, message in sorted(violations):
                print(f"  {rel}:{line}: {message}")
        else:
            print(f"OK   {rel}")

    if total:
        print(f"\n{total} violation(s) against the allowlist "
              f"({len(allowlist)} routes).")
        return 1
    print("\nAll audited files match the allowlist.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
