# 0004. Config schema single source

- Status: accepted

## Context

Settings must apply safely (partial failure, restart-required vs immediate
changes) and be shared by the native UI, the worker, and validation. Duplicated
defaults between Swift and Python drift silently.

## Decision

- `contracts/config.schema.json` is the single source for the settings
  schema; `contracts/ipc.schema.json`, `error-codes.json`, and
  `runtime-paths.schema.json` do the same for IPC, errors, and paths.
- The worker's `ConfigAdapter` (`sumire/runtime/config_adapter.py`) owns the
  transaction protocol: `config.prepare` (patch + expected revision →
  candidate revision with apply mode and warnings), `config.apply`,
  `config.abort`. The native side never mutates config files directly.
- Persisted state: `Config/current.json`, `Config/pending.json` (while
  changing), `Config/last-good.json` (rollback), with a positive-integer
  revision.

## Native setup launch overlay (alpha)

The native wizard stages its non-secret overrides in memory. A candidate
worker receives `SUMIRE_SETUP_TUNING` at spawn, merges the object onto the
worker baseline, and validates it with `contracts/config.schema.json` before
opening a listener. The app persists the same overlay under `setup_runtime`
in the atomic native `settings.json` write only after the authenticated probe
succeeds. An ordinary native worker launch reapplies that overlay; existing
installations without it keep their worker baseline. The setup wizard never
rewrites the worker-owned `current.json`. API-key material stays in Keychain
and only a verifier goes to the worker. This is a startup path; overlapping
worker-control IPC changes are not a substitute for editing native preferences.

## Alternatives considered

- Generating Swift types from the schema at build time and keeping Python
  authoritative: acceptable future step, but v1 keeps one hand-written schema
  plus adapter to limit surface while alpha moves fast.
- UserDefaults as the source of truth: scatters semantics across two
  languages; rejected.

## Consequences

- Every settings change is a reviewed revision with an explicit apply mode;
  failed applies fall back to last-good.
- Contract changes require code changes in the same PR
  (`make contracts` validates).
