# Release checklist (alpha)

Used for each sumire release candidate. Check items against real artifacts;
do not tick from memory. See the [maintenance runbook](../development/maintenance.ja.md) and [baseline specification](../../specs/alpha11-baseline/spec.md). A local QA DMG is not a release; do not push, tag for release, publish, or deploy without separate explicit approval.

## Pre-release

- [ ] `main` is green: `make contracts`, `make lint`, `make test`.
- [ ] `scripts/audit_routes.py` passes for the distribution server
      (`sumire/runtime/server.py`); known legacy-surface findings in
      `sumire/server.py` are reviewed, not silently ignored.
- [ ] `scripts/audit_update_origin.sh` shows no upstream update URL in
      `apps/sumire-mac/Sources`, `apps/sumire-mac/Resources`, `sumire/`
      (legacy admin/bench-corpus hits reviewed).
- [ ] `upstream.lock.json` matches the actual base commit; any new upstream
      pick is recorded with SHA and reason.
- [ ] Version/build bumped consistently (build script `APP_VERSION`,
      product identity, CHANGELOG entry).
- [ ] `docs/release/known-limitations.md` reflects the actual state — no
      limitation listed as fixed unless verified on device.

## Build and package

- [ ] `apps/sumire-mac/Scripts/build.sh release` produces `sumire.app`
      (SwiftPM, ad-hoc signed inside-out).
- [ ] Bundle checks: `sumire` namespace only, embedded CPython 3.11,
      contracts and profiles present, `admin/` and `__pycache__` excluded,
      `LSUIElement=true`, bundle identity sumire-specific.
- [ ] With full Xcode 26+, Icon Composer assets build into `Assets.car` (Aqua/DarkAqua) and `AppIcon.icns`; validate the corresponding Info.plist keys.
- [ ] For the PyAV wheel, verify the license and exact build of its bundled
      FFmpeg and codec libraries and prepare the corresponding license notices,
      source availability, and relinking information before external distribution.
- [ ] DMG produced (`make-dmg.sh`): `sumire-<version>-arm64.dmg`. Mount it read-only, verify the app's strict code signature again, compare payloads, and eject.
- [ ] SHA-256 recorded for the DMG; manifest/signature step noted as
      pending until release CI and signing keys exist.

## Post-release verification

- [ ] Install on a clean Mac (or fresh user): first-launch approval via
      System Settings → Privacy & Security works; app appears in menu bar
      only (no Dock icon).
- [ ] Setup downloads/imports the model into sumire-owned roots; oMLX
      sentinel data unchanged.
- [ ] API smoke test: `GET /health`, `GET /v1/models`, one
      `/v1/chat/completions` request with the Settings key.
- [ ] Uninstall plan and failure behavior verified with isolated data. Both
      choices preserve oMLX and imported original model files. Do not run
      destructive verification against the production install.
- [ ] Update check behavior matches ADR 0006 (disabled while owner is
      unset; manual check path if enabled).

## Record

- [ ] Record source SHA, DMG hash, toolchain and test Mac (chip/RAM/OS), test results and unverified cases. Only after approval, tag `vX.Y.Z-alpha.N` on the release commit and write the release notes.
- [ ] Attach known limitations (or link this document) to the release.
