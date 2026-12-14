# 0007. In-RAM request telemetry for the 24-hour dashboard

- Status: accepted (in force in the local development candidate; not installed to production)
- Date: 2026-12-10

## Context

The menu-bar dashboard shows request counts, decode/prefill throughput, and
cache reuse for the last 24 hours. ADR 0005 forbids request/response logging
and cumulative stats files, so the numbers must be aggregate-only and must not
create a new on-disk record of usage.

## Decision

- The worker emits a private IPC `telemetry.completed` event after each
  completed generation, carrying only five bounded numbers
  (`input_tokens`, `cached_tokens`, `decode_tokens`, `prefill_seconds`,
  `decode_seconds`), schema-validated in `contracts/ipc.schema.json`.
- The app aggregates samples into 1-minute buckets (1440 slots) owned by
  `DashboardHistory` in RAM. Buckets are indexed by elapsed time on a
  monotonic clock, so wall-clock changes (NTP, timezone) never wipe history.
- Rates are weighted totals (tokens ÷ measured seconds); prefill includes the
  first decode step; no data renders as "—", never as 0.
- Persistence rules: worker restart keeps history (the app owns it); a full
  app quit clears it. Nothing is written to disk.

## Alternatives considered

- Persisting aggregates to the State directory: rejected; it recreates the
  usage-history file ADR 0005 excludes and needs retention pruning.
- Reporting through the HTTP API: rejected; it would expose telemetry on the
  network surface and grow the audited route allowlist.

## Consequences

- `sumire/runtime/engine.py`, `apps/sumire-mac/Sources/App/DashboardHistory.swift`,
  and `ServerProcess.onGenerationCompleted` implement the path; the IPC schema
  and unit tests on both sides pin the five-key contract.
- History is lost on app quit by design; the dashboard footer states this.
