# Contributing to sumire

sumire is a standalone macOS menu bar app derived from
[jundot/omlx](https://github.com/jundot/omlx) v0.8.5 (Apache-2.0, with
modifications). The upstream contributor guide remains at
[docs/CONTRIBUTING.md](docs/CONTRIBUTING.md) for history; the rules below are
the sumire-specific summary. Coding agents should read [AGENTS.md](AGENTS.md).

## Ground rules (inherited from upstream conventions)

- Find the cause first; fix where the behavior first goes wrong.
- Smallest change that fixes the cause. No speculative fallbacks, retries, or
  switches around a fix.
- One problem per pull request. A bug fix gets one regression test where a
  test is practical.
- Keep upstream copyright, license notices, and third-party names intact when
  touching derived code.

## sumire constraints

- **Namespace and paths.** Product-owned code lives in `sumire/` (Python) and
  `apps/sumire-mac/` (Swift). Runtime data goes only under sumire-owned roots
  (`~/Library/Application Support/sumire`, `~/Library/Caches/sumire`, ...).
  Never read or write oMLX paths, the shared HF cache, or `~/.omlx`.
- **Distribution surface.** The shipped server is `sumire/runtime/server.py`
  with exactly the routes in [`contracts/api-routes.json`](contracts/api-routes.json).
  No web admin UI and no quantization-creation feature in the product.
  `scripts/audit_routes.py` and `scripts/audit_update_origin.sh` check this.
- **Models.** Only the two profiles in [`profiles/models/`](profiles/models/)
  are supported. Record verified revisions and sizes in the profile; do not
  invent values.
- **Permissions.** Keep entitlements minimal (`apps/sumire-mac/Resources/sumire.entitlements`).
  New entitlements need a reason in the PR.
- **Logging.** Do not add persistent logging to the normal path. Normal
  operation writes nothing to disk; only bounded failure events and manual
  diagnostic sessions (see `docs/decisions/0005-minimal-logging.md`).
- **Updates.** The app fetches updates only from sumire's own GitHub
  Releases; never reference the upstream repo for updates.

## Pull requests

- Branch from `main`; keep one purpose per PR (upstream T/G/R/A IDs help
  where they apply).
- Run `make contracts`, `make lint`, and `make test` for Python changes; run
  the audit scripts when routes, bundle contents, or update URLs may change.
- Run `make app` when you change `apps/sumire-mac/`.
- In the PR text, list what you ran on which Mac/model and what remains
  untested. Do not commit work logs or benchmark scratch files.

## Issues

Bug reports: sumire version, macOS version, chip/RAM, model variant,
MTP/KV settings, reproduction steps. Do not paste secrets, full logs, or
personal absolute paths into public issues. Vulnerability reports go through
[SECURITY.md](SECURITY.md) (private), not public issues.
