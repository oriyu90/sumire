# Changelog

All notable changes to this project are documented here. Versions follow
[SemVer](https://semver.org/); sumire's version line is independent of
upstream oMLX.

## v0.1.0-alpha.1 (development stage, not yet tagged)

First alpha of the sumire product line: a standalone macOS menu bar app
(no Dock icon) for local Qwen4-35B-A3B inference with MLX, derived from
[jundot/omlx](https://github.com/jundot/omlx) v0.8.5 (Apache-2.0, with
modifications; base commit recorded in `upstream.lock.json`).

### In this alpha

- Menu bar app (`apps/sumire-mac`, `LSUIElement`) with a settings UI:
  General, Model & storage, Memory, Cache, Generation (MTP OFF/ON),
  Connection, Status & maintenance.
- Two supported model profiles: `oq4e` (verified revision) and `oq2_5e`
  (pending verification, shown as unverified).
- Distribution inference worker: embedded CPython 3.11 running
  `sumire.runtime.bootstrap` over a private socketpair IPC, serving exactly
  the six routes in `contracts/api-routes.json`
  (`/health`, `/v1/models`, `/v1/chat/completions`, `/v1/completions`,
  `/v1/messages`, `/v1/responses`) on `127.0.0.1:8124`.
- sumire-owned paths and identity (no oMLX data, cache, or CLI fallback);
  OpenAI-compatible API with a per-installation key in the app Keychain.
- Minimal logging: nothing persistent in normal operation; bounded failure
  events and manual diagnostic sessions only.
- Repo documentation, ADRs (`docs/decisions/`), release docs, and audit
  scripts (`scripts/audit_routes.py`, `scripts/audit_update_origin.sh`).

### Known limitations (alpha scope)

- Separate N-gram offload storage: not implemented.
- KV-cache quantization: not implemented.
- 96 GB-class Mac RAM mode: unverified.
- End-to-end inference with the real model: not yet verified on device.
- `oq2_5e` model: revision unverified.
- Localization: 6 target locales, not complete.
- Full-deletion helper: not implemented.
- Update checks are disabled until the GitHub owner/repo identity is fixed
  at build time; distribution builds are ad-hoc signed and not notarized
  (first launch needs manual approval).
- No web admin UI; no quantization-creation feature.

See [docs/release/known-limitations.md](docs/release/known-limitations.md)
for the full list.
