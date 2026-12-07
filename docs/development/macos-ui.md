# sumire macOS Native UI — Early Development Notes

> Historical notes, not current build or UI instructions. See the [alpha.11 architecture](../../specs/alpha11-baseline/spec.md), [UI design plan](../DESIGN.md), and [maintenance runbook](maintenance.ja.md). The release app does not build from an oMLX donor or use `-I`; settings now have nine destinations and alpha.11 compiles Icon Composer assets with full Xcode 26 or later.

## Architecture Overview

**sumire.app** is a menu-bar-only macOS application (LSUIElement=true) built with SwiftUI and AppKit. It manages a single Python worker process (`sumire.runtime.bootstrap`) via a private socketpair IPC channel.

### Key Components

| Component | Location | Responsibility |
|-----------|----------|----------------|
| `SumireApp` | `Sources/App/SumireApp.swift` | SwiftUI App entry point, Window scene for Settings |
| `AppDelegate` | `Sources/App/AppDelegate.swift` | App lifecycle, menubar bootstrap, server management |
| `MenubarController` | `Sources/Menubar/MenubarController.swift` | NSStatusItem menu, status display, actions |
| `ServerProcess` | `Sources/Server/ServerProcess.swift` | Worker process lifecycle, health checks, auto-restart |
| `PythonRuntime` | `Sources/Server/PythonRuntime.swift` | Embedded Python location, environment allowlist |
| `IPCClient` | `Sources/Config/IPCClient.swift` | Native↔Worker protocol (4-byte length + JSON) |
| `SumirePaths` | `Sources/Config/SumirePaths.swift` | Single source of truth for all filesystem paths |
| `AppConfig` | `Sources/Config/AppConfig.swift` | User settings (persisted to Config/settings.json) |
| `UpdateController` | `Sources/Updater/UpdateController.swift` | sumire-only GitHub Releases update checks |
| `WelcomeWindow` | `Sources/Welcome/WelcomeWindow.swift` | 9-step first-run setup wizard |
| `SettingsView` | `Sources/App/SettingsView.swift` | 7-category native settings window |

### Product Identity

- **Display name**: `sumire` (never translated, all languages)
- **Bundle ID (release)**: `app.oriyu90.sumire`
- **Bundle ID (dev)**: `app.oriyu90.sumire.dev`
- **Default API port (release)**: 8124
- **Default API port (dev)**: 8125
- **Keychain service**: `app.oriyu90.sumire.api-key`
- **URL scheme**: `sumireapp://`

### Data Roots (NO FALLBACKS)

```
Application Support: ~/Library/Application Support/sumire/
  Config/           → settings.json, current.json (atomic)
  State/            → restart_budget.json, installation_id
  Ownership/        → manifest.json (for complete removal)
  Models/           → model snapshots
  Ngram/            → N-gram sidecars
  Runtime/          → worker cwd, control.sock
  Operations/       → download/import staging
  Logs/             → server.log

Caches: ~/Library/Caches/sumire/
  Prefix/           → SSD prefix cache
  Download/         → download staging
  HuggingFace/      → private HF cache (NO shared cache)
  Runtime/          → worker temp
  Diagnostics/      → 10-min diagnostic sessions
  Updates/          → update staging
```

### Worker Launch Contract (per pm-core agreement)

**Command**: `python3.11 -I -B -m sumire.runtime.bootstrap`
**CWD**: `~/Library/Application Support/sumire/Runtime` (dev: `sumire-dev`)
**IPC**: socketpair(AF_UNIX, SOCK_STREAM), worker FD → `SUMIRE_IPC_FD`
**Frame**: 4-byte big-endian length + UTF-8 JSON, max 256 KiB

**Environment Allowlist (explicit only, no inheritance):**
- `PYTHONHOME`, `PYTHONPATH`, `PYTHONDONTWRITEBYTECODE=1`
- `SUMIRE_IPC_FD`, `SUMIRE_CONFIG_PATH`, `SUMIRE_INSTALLATION_ID`, `SUMIRE_ROOT`
- `SUMIRE_SUPERVISED=menubar`, `SUMIRE_STARTUP_NOTICE_PATH`
- `HF_HOME`, `HF_HUB_CACHE`, `HF_HUB_DISABLE_TELEMETRY=1`
- `HF_HUB_DISABLE_PROGRESS_BARS=1`, `DO_NOT_TRACK=1`
- `XDG_CACHE_HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_RUNTIME_DIR`
- `TMPDIR`, `HOME`
- `MallocSpaceEfficient=1`
- **Blocked**: `OMLX_*`, `HF_TOKEN`, `DYLD_*`, `PYTHONSTARTUP`, proxy vars

**IPC Protocol:**
- Worker → Native first message: `runtime.ready { protocol_version, worker_epoch, build }`
- Native → Worker: `runtime.hello { protocol_version, native_epoch, installation_id, config_path }`
- Methods: `runtime.status`, `config.prepare`, `config.apply`, `config.abort`, `engine.prepare`, `model.import`, `model.verify`, `cache.clear`, `diagnostics.start`, `diagnostics.stop`, `worker.shutdown`

### Menubar Menu Structure

1. Status header (colored: green/blue/orange/red/gray)
2. Force Restart (unresponsive/failed/blocked only)
3. Stop Server (running/starting/stopping/unresponsive)
4. Start Server (stopped/failed/blocked)
5. Separator
6. Overview (model, memory, active, waiting)
7. Copy Connection ▸ (API URL, Model ID, API Key)
8. Separator
9. Settings… (Cmd-,)
10. State & Diagnostics
11. Separator
12. Check for Updates… (disabled if owner not set)
13. Separator
14. About sumire
15. Separator
16. Quit sumire (Cmd-Q)

### Settings Categories (7 sections)

| Category | Sections |
|----------|----------|
| General | General, Startup, Appearance |
| Model & Storage | Model, Storage |
| Memory & Cache | Memory, Cache |
| Generation | Generation, Prefill |
| Connection | Connection |
| State & Maintenance | Diagnostics, Maintenance |

### Build System

```bash
# From repository root:
apps/sumire-mac/Scripts/build.sh          # Release build → build/Stage/sumire.app
apps/sumire-mac/Scripts/build.sh debug    # Debug build
apps/sumire-mac/Scripts/build.sh swift    # Swift-only rebuild (reuse Python embed)
apps/sumire-mac/Scripts/make-dmg.sh       # Create sumire-<version>-arm64.dmg
```

**Donor Python**: `/Applications/oMLX.app/Contents/Resources/Python/` (cpython-3.11 + framework-mlx-base)
- Copied verbatim by `build.sh` into `Contents/Resources/Python/`
- Ad-hoc signed: `codesign --force --sign -` (inner first, then bundle)

### Signing & Distribution

- **Ad-hoc only** (no Developer ID, no notarization)
- `CODE_SIGN_IDENTITY="-"` in Xcode build settings
- `codesign --force --sign -` on all embedded Mach-O files, then bundle
- DMG: UDZO format with Applications symlink

### Localization (6 locales)

String Catalog: `Resources/Localizable.xcstrings` (to be created)
Locales: `ja`, `en`, `zh-Hans`, `zh-Hant`, `pt-BR`, `pt-PT`

### Known Gaps / TODO

- [ ] String Catalog (`.xcstrings`) with all UI strings
- [ ] Menubar icon assets (MenubarOutline, MenubarFilled in Assets.xcassets)
- [ ] Full IPCClient integration in ServerProcess/AppServices
- [ ] ConfigCoordinator (atomic current.json, pending/last-good)
- [ ] VolumeBudgetCoordinator, OwnershipStore, EventStore, DiagnosticSession
- [ ] SumireUpdateService (manifest signature verification)
- [ ] Unit tests (Swift: paths, identity, env allowlist, IPC framing, restart budget, EventStore)
- [ ] Smoke test: `open -a sumire.app`, wait 2s, verify menubar + worker spawn
- [ ] DMG build verification
- [ ] Localization audit script (detect English fallbacks)

### Differences from pm-core Contract (to be reconciled)

| Aspect | This Implementation | pm-core Contract | Resolution |
|--------|---------------------|------------------|------------|
| Config path | `SUMIRE_CONFIG_PATH` → `Config/current.json` | Same | ✅ Aligned |
| IPC frame | 4-byte BE + JSON, max 256 KiB | Same | ✅ Aligned |
| Worker epoch | `worker_epoch` in `runtime.ready` | Same | ✅ Aligned |
| Installation ID | `SUMIRE_INSTALLATION_ID` (UUID) | Same | ✅ Aligned |
| Methods | Full set implemented in IPCClient | Same | ✅ Aligned |
| Config prepare/apply | `config.prepare`, `config.apply`, `config.abort` | Same | ✅ Aligned |

**Note**: If pm-core implementation differs in method names, env var names, or frame format, **pm-core wins**. Differences will be documented in final report.