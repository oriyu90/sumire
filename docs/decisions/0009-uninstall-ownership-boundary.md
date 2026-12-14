# 0009. Ownership-bounded uninstall

- Status: accepted (in force in the local development candidate; destructive path untested against production)
- Date: 2026-12-10

## Context

Settings offers "uninstall" (keep models / also remove managed models). The
app may only ever delete what it owns: imported originals live in user-chosen
folders, and other volumes may hold unrelated checkpoints that merely look
similar. Deletion is destructive and must never run when identity is uncertain.

## Decision

- `UninstallPlan` builds the target list first: the app bundle plus fixed
  data-root directories (`Config`, `State`, `Ownership`, `Ngram`, `Runtime`,
  `Operations`, `Logs`, `Cache`) and the `base-path` file. Every target is
  stamped with device, inode, mode, and owner via `lstat`; symlinks are
  refused. Model checkpoints additionally stamp their directory entries and
  ctimes, so any content change after the user confirms aborts before any
  side effect.
- External checkpoints qualify for deletion only when the download ownership
  receipt (`ModelDownload.ownershipReceiptName`) matches the pinned revision
  and the checkpoint validates. Internal-root checkpoints qualify when they
  consist solely of symlinks to a validated import. Imported originals are
  verified preserved: any preserved path that resolves into an outgoing path
  aborts the plan.
- Execution order: verify all → remove registration (Keychain key, login
  item, defaults domain) → Trash models, then data, then the app, re-verifying
  each target immediately before its move. Failure stops and reports
  incomplete; the Trash is never emptied and no privilege escalation happens.
- DEBUG builds and non-standard locations refuse the destructive path entirely.

## Alternatives considered

- `rm -rf` on a computed root: rejected; a moved or replaced directory must
  not be followed.
- Deleting only the data root and leaving the app: rejected; the user asked
  for a complete removal choice with an explicit model-keeping alternative.

## Consequences

- `UninstallPlan.swift`, `AppDelegate.confirmUninstall/uninstall`, and
  `ModelDownload` receipts implement the boundary; `UninstallPlanTests`
  covers ownership, originals preservation, symlink refusal, and
  post-confirmation change refusal.
- A failed uninstall may leave items partially in the Trash; the error text
  directs the user to check the Trash and Login Items before retrying.
