# Security Policy

## Reporting a vulnerability

Please report vulnerabilities to the maintainer through
[GitHub private vulnerability reporting](https://github.com/oriyu90/sumire/security/advisories/new),
rather than public issues or pull requests. Do not put secrets (API keys,
personal paths, private data) in a public issue when describing a problem.

Include the sumire version (or commit), macOS version, Mac chip and RAM,
model variant, MTP/KV settings if relevant, a reproducible example, and the
demonstrated impact. Clearly state the access an attacker needs. Scanner
output alone is not sufficient.

## Supported versions

Security fixes target the latest release and `main`. sumire is at the
`v0.1.0-alpha.1` development stage; older alpha builds may require an
upgrade.

## Scope and trust assumptions

sumire is a single-user local app: the API listener binds to `127.0.0.1` and
the worker process is private to the app (socketpair IPC, no shared
filesystem socket).

- Local users and processes on the same Mac are trusted. Isolation from
  hostile local accounts or an already compromised host is outside the threat
  model.
- The OpenAI-compatible API is authenticated with a per-installation API key
  stored in the app's own Keychain service. An API authentication bypass or
  unintended file access is in scope.
- The inference worker runs embedded, sumire-owned Python; no user shell,
  `PATH`, or home-directory environment is inherited. Environment values are
  generated from sumire's own path contract before the worker starts.
- Model downloads come only from the two pinned Hugging Face repositories;
  updates come only from sumire's own GitHub Releases (see
  `docs/decisions/0006-update-trust-boundary.md`). No telemetry is sent.
- Distribution builds are currently ad-hoc signed and not notarized; the
  trust boundary tightens when Developer ID signing and notarization land.
