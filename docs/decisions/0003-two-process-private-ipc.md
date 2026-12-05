# 0003. Two-process design with private IPC

- Status: accepted

## Context

The product is a menu bar app plus an inference worker. Upstream runs one
server process reachable through an admin API and a web UI. sumire ships no
web UI, must not expose extra listeners or filesystem sockets, and must keep
stdout/stderr out of log files.

## Decision

- Two processes: the SwiftUI app (native) and an embedded CPython worker
  started as `python -I -B -m sumire.runtime.bootstrap`.
- Control channel: a private `socketpair(AF_UNIX, SOCK_STREAM)` inherited by
  the worker (`SUMIRE_IPC_FD`), framed as 4-byte big-endian length + UTF-8
  JSON, max 256 KiB. No shared filesystem socket, no admin API surface in
  the distribution worker.
- The HTTP API (`sumire/runtime/server.py`, six routes from
  `contracts/api-routes.json`) is the only network surface, bound to
  `127.0.0.1:8124`.
- Worker stdout/stderr go to `/dev/null`; structured events flow through the
  IPC queue; fatal errors arrive as `WORKER_FATAL` with a code only.

## Alternatives considered

- One process (app embeds Python in-process): Metal/GPU and crash isolation
  argue for a separate worker; rejected.
- Unix domain socket file + HTTP admin API like upstream: more surfaces to
  secure and clean up; rejected.

## Consequences

- The worker cannot be probed by PID name or port alone; the app matches
  installation id, epoch, and its own bind result.
- Crash isolation and independent restart of inference are possible without
  touching the UI process.
- Design contract: `docs/development/bootstrap-worker-design.md`.
