# 0006. Update trust boundary

- Status: accepted (partially in force)

## Context

sumire must update itself independently of oMLX: no runtime reference to the
upstream repository, releases, or update server, and no implicit trust of
whatever GitHub answers.

## Decision

- Updates come **only** from sumire's own GitHub Releases
  (`github.com/<owner>/sumire`); upstream oMLX releases never trigger a
  sumire update, and a failed sumire update never falls back to oMLX.
- The feed origin is fixed at build time in `ProductIdentity`
  (`githubOwner`/`githubRepo`, injected via xcconfig/env); settings, IPC, and
  environment cannot rewrite it. **Current state:** `githubOwner` is empty,
  so update checks are disabled in development builds.
- Acceptance rules (plan §16.4): HTTPS only; repository/release-tag/asset
  matching against the fixed repo; a signed manifest (product id, repo id,
  tag, version, build, bundle id, arm64, minimum macOS, asset name, bytes,
  SHA-256) verified with an Ed25519 detached signature against a key built
  into the app before the asset is selected; DMG size/SHA verified, then
  code-signature identity checks.
- **Signing reality at alpha:** builds are ad-hoc signed and not notarized
  (no Developer ID / notary yet), so the signature checks tighten only when
  release CI lands. Auto-check defaults OFF; manual check always available.

## Alternatives considered

- Sparkle with an upstream-compatible feed: reuses upstream plumbing but
  keeps a foreign trust root; allowed later only with a sumire feed, key,
  and rollback support.
- Following upstream `main` automatically: rejected; tag-level manual syncs
  decided by the developer (ADR 0001).

## Consequences

- `apps/sumire-mac/Sources/Updater/UpdateController.swift` references only
  `ProductIdentity` owner/repo (currently `sumire`, owner empty → disabled);
  no upstream update URL remains in app sources.
- Keys and notary credentials live in protected CI secrets, never in the
  repo.
