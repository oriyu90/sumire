# 0001. Fork with inherited history

- Status: accepted
- Date: 2026-12-05 (planning; repo initialized from upstream history)

## Context

sumire is a separate product derived from oMLX v0.8.5, but it must keep
independent tags, releases, CI, and identity while preserving the upstream
code lineage, copyright, and license.

## Decision

Create a new independent repository (`oriyu90/sumire`) that inherits the
upstream Git history up to a fixed commit (`318f6c65...`, tag v0.8.5,
recorded in `upstream.lock.json`) instead of using GitHub's fork button.
Upstream stays a read-only `upstream` remote (push disabled) used only by
the developer for manual, reviewed syncs on `upstream-sync/...` branches.

## Alternatives considered

- GitHub fork network: attaches fork metadata and inherits upstream
  workflow/bot settings; independence of tags, Actions, and Releases is
  weaker.
- Squash into a single initial commit: loses per-change provenance and the
  ability to diff against upstream cleanly.

## Consequences

- sumire tags, Releases, and CI are independent from day one.
- Upstream copyright, Apache-2.0 LICENSE, NOTICE-style headers, and third
  names are preserved; changes are documented here and in
  `upstream.lock.json`.
- Upstream syncs are manual and reviewed; an upstream release alone never
  creates a sumire release.
