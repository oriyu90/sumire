# 0002. Product namespace and owned paths

- Status: accepted

## Context

Upstream oMLX resolves its data root through `OMLX_BASE_PATH` →
`~/Library/Application Support/oMLX/base-path` → `~/.omlx`, and ships a CLI
shim. sumire must be a separate product that can coexist with, and be
deleted independently of, oMLX without touching any shared default.

## Decision

- Product-owned namespace everywhere: Python package `sumire/`, Xcode/SwiftPM
  project `apps/sumire-mac`, distribution name `sumire`, bundle display name
  `sumire`.
- Data lives only under lowercase sumire-owned roots:
  `~/Library/Application Support/sumire/`, `~/Library/Caches/sumire/`,
  `~/Library/Logs/sumire/`, and a dedicated `sumire/` folder on any selected
  external volume.
- `SumirePaths` (native) and `sumire.runtime.paths` (Python) are the only
  path resolvers; no fallback to `~/.omlx`, upstream base paths, the shared
  HF cache (`~/.cache/huggingface`), cwd, or PATH lookups.
- The worker runs embedded sumire-owned Python with an allowlisted
  environment generated from the path contract.

## Alternatives considered

- Reusing upstream module names with a product theme: keeps implicit
  fallbacks to oMLX defaults alive; rejected.
- Sharing the HF cache with oMLX: saves disk but couples deletion and
  ownership; rejected for v1 (cost explained in setup UI).

## Consequences

- Both apps can be installed, updated, and fully deleted independently.
- Disk usage is duplicated per app by design; ownership markers protect
  roots from accidental deletion and cross-product reuse.
