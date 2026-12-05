# Instructions for sumire

These rules are for coding agents that work in this repository. sumire is a
standalone macOS menu bar app derived from [jundot/omlx](https://github.com/jundot/omlx)
v0.8.5 (Apache-2.0, with modifications). The human guide is
[CONTRIBUTING.md](CONTRIBUTING.md).

These rules apply to the lines you add or change. Older code inherited from
upstream does not always follow them, and it is not a model to copy.

## Commands

- `make contracts` validates the contract files against their schemas.
- `make lint` syntax-checks the `sumire/runtime/` modules.
- `make test` runs the unit and integration tests (`python -m unittest`). Run
  the tests for the code you changed first, then the full target.
- `apps/sumire-mac/Scripts/build.sh` builds `sumire.app` via SwiftPM and
  ad-hoc signs it. Run it when you change `apps/sumire-mac/`. Note: the
  Makefile's `app` target still points at the inherited upstream script
  (`apps/omlx-mac/Scripts/build.sh`); prefer the sumire script until the
  Makefile is migrated.
- `scripts/audit_routes.py` and `scripts/audit_update_origin.sh` check the
  distribution surface (routes) and the update origin. Run them when you
  change routes, bundle contents, or update URLs.

## Layout

- `sumire/` is the Python package. The **distribution server** is
  `sumire/runtime/` (bootstrap over private IPC plus the minimal API server
  in `sumire/runtime/server.py`, exactly the routes in
  `contracts/api-routes.json`). Its design contract is
  `docs/development/bootstrap-worker-design.md`.
- `sumire/server.py` and `sumire/admin/`, `sumire/api/`, `sumire/cluster/`
  etc. are the inherited upstream server surface, used by the dev CLI
  (`sumire serve`) and tests — not by the shipped app. Do not grow the
  distribution surface there by accident.
- `apps/sumire-mac/` is the SwiftUI menu bar app (the product). It starts
  `python -I -B -m sumire.runtime.bootstrap` as a subprocess and talks to it
  over a private socketpair IPC.
- `apps/omlx-mac/`, `apps/omlx-web/`, `apps/omlx-cuda-helper/` are upstream
  legacy directories kept for history and the Python donor. The web UI is
  **not** a distribution target.
- `sumire/patches/` holds runtime patches for the pinned mlx-lm and mlx-vlm.
  A fix for their behavior goes there.
- `contracts/` is the single source for API routes, config schema, error
  codes, IPC, and runtime paths. Change contracts and code together.

## Before you write code

- Read the callers and the tests of the code you change before you edit it.
- Find the cause first. Fix the place where the behavior first goes wrong,
  not the place where the symptom shows.
- Do not ship a fix for a cause you have not confirmed.
- Make the smallest change that fixes the cause. Reuse the code path that
  already exists.
- Do not fix a bug by turning a feature off, skipping it for one model, or
  adding a switch that disables it.
- Do not add a setting, a fallback, a retry or a cooldown as extra defense
  around a fix. Do not add a guard for a state that cannot occur.
- Do not add an environment variable that switches behavior unless the native
  side generates it from the sumire path contract. If the user needs a
  toggle, make it a setting with an entry in the settings UI.
- Do not mix unrelated cleanup into the change.

## Product constraints (sumire-specific)

- **Namespace.** Product-owned Python is `sumire/` (`import sumire`). Never
  add an `omlx`-named package, entry point, or compatibility shim to the
  distribution. Upstream names in comments, license notices, and
  `packaging/upstream-path-map.json` are fine.
- **Paths.** Runtime data lives only under sumire-owned roots resolved by
  `SumirePaths` / `sumire/runtime/paths.py`. No fallback to `~/.omlx`,
  upstream base paths, the shared HF cache, `cwd`, or `PATH` lookups.
- **Environment.** The worker environment is built by the native side from
  an allowlist (`HF_*`, `XDG_*`, `TMPDIR`, ...). Do not inherit the user
  shell environment; do not read `OMLX_*` variables.
- **Logging.** Normal operation writes nothing to disk. No access logs, no
  per-request logging, no usage-history writer, no cumulative stats file.
  Failures become small bounded structured events (cap: a few MB total);
  detail comes only from a manual diagnostic session. Before adding any log
  or print, check `docs/decisions/0005-minimal-logging.md` and plan §21.
  Worker stdout/stderr goes to `/dev/null`; communicate through the IPC
  event queue.
- **Updates.** The app checks only sumire's own GitHub Releases. Never point
  an update URL at `jundot/omlx`.
- **Entitlements and identity.** Keep the sumire bundle identity, Keychain
  service, and entitlements; do not reuse upstream ones.

## Comments

- Do not add a comment that restates the code or explains your change. Keep
  a comment only for behavior that an external dependency forces, or for an
  invariant the code cannot check. One or two lines.
- The comments already in a file are not a model to copy. Match the file in
  naming and idiom, not in comment density.
- Do not write "do not remove" or "keep in sync" in a comment. Enforce that
  constraint with a test or an assert.
- Add a docstring only to a public function or class. Use ASCII punctuation
  in comments and docstrings.

## Code

- Put imports at the top of the file. An optional dependency goes there too,
  inside `try` and `except ImportError`.
- Validate input where it enters (API request, config file, IPC frame).
  Inside, do not check again.
- Do not catch an exception to hide it. No `except: pass`.
- Return early instead of nesting.
- When you replace an internal function, move its callers and delete the old
  one. Leave no compatibility layer and no parallel old and new path.
- Keep one rule or value in one place.
- Leave no `TODO`, commented-out code, unused import, debug print or scratch
  file in the diff.
- Do not reformat lines you did not change.

## Tests

- A bug fix gets one regression test where a test is practical. It fails
  without the fix and passes with it.
- Put the test in the existing test file for that code, and reuse its
  fixtures and helpers.
- Assert what a caller can observe, with the exact value.
- Do not skip, loosen or delete an existing test to make your change pass.

## Pull requests

- Search open pull requests for the same fix before you start.
- Keep one problem in one pull request.
- Upstream syncs land on dedicated `upstream-sync/...` branches and keep the
  original SHAs (`git cherry-pick -x` or manual port recorded in
  `upstream.lock.json`). Never squash upstream history into one commit.
- Do not commit work logs, personal test notes or benchmark scripts.
