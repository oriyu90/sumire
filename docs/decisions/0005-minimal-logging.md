# 0005. Minimal logging

- Status: accepted

## Context

Upstream oMLX keeps an access log, a usage-history database, cumulative
stats, and per-request INFO logging. sumire targets quiet unattended
operation: the user should never have to clean logs, and disk writes should
not correlate with inference traffic.

## Decision

- Normal operation writes **nothing** to disk for logs: no access log, no
  prompt/response/token storage, no usage-history DB, no cumulative
  `stats.json`. Screen state comes from fixed-capacity RAM counters.
- Only failures that need attention are recorded, as small structured
  events with an allowlisted schema: RAM ring ≤128 events / 256 KiB;
  event files ≤4 × 1 MiB (≤4 MiB total), ≤256 KiB per UTC day, ≤7 days;
  per-fingerprint dedup (first record + counter for 10 min).
- Manual detailed diagnostics: opt-in from Settings, ≤10 minutes, ≤16 MiB
  per session, kept ≤48 h; one at a time. Total app-managed log area ≤20 MiB.
- One writer (native `EventStore`); Python sends bounded-queue events.
  Worker stdout/stderr go to `/dev/null`; no raw full-text capture.

## Alternatives considered

- Keeping upstream's usage history behind a setting: adds a DB writer and
  retention policy for a UI sumire does not ship; rejected.
- Rotating text log files: unbounded growth pressure and grep-friendly but
  noisy; structured bounded events chosen instead.

## Consequences

- Log OFF does not mean cache OFF: the SSD prefix cache is a separate,
  user-chosen feature with its own budget.
- Disk-full or writer failure stops only persistent recording
  (`LOG_STORAGE_UNAVAILABLE` state); inference is never stopped for logs.
- Full spec: plan §21; observability wiring in `sumire/runtime/observability.py`.
