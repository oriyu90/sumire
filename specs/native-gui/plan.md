# Implementation and validation

Use the [BAMA-led design plan](../../docs/DESIGN.md). Preserve the alpha.9 setup state machine, AppKit window ordering, service actions, settings I/O and user data. Use a two-column setup assistant, one form page at a time, and a native command hierarchy. No additional dependencies. Lead owns wizard/window routing and final packaging; Settings and menu bar have disjoint source ownership.

Verification: inspect integrated diff, compile with the package's macOS 15 target, run Swift and existing runtime tests, lint locales, capture native window appearances using isolated test inputs, exercise wizard and settings navigation including invalid fields, check status and keyboard paths, and validate the DMG mounted read-only. Record which Mac/system states are sampled, and any paths not exercised (e.g. actual login registration).
