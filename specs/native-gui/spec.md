# Native GUI remake

- **GUI-1 · P1** As a first-time user I can see where I am and what is next. Keep all nine separate pages (eight for model reconfiguration), no collapsed settings or bypass of validation. Model downloads do not lock unrelated pages. Cancel and probe/commit behavior match alpha.9.
- **GUI-2 · P1** As an operator I can navigate Settings by topic, see what changes take effect and find the same controls/deep links as before. Existing configurations require no migration. Command-comma reaches Settings or redirects to unfinished setup.
- **GUI-3 · P1** As a menu-bar user I can tell whether I can connect and find start/stop, connection, monitoring and settings commands. Stopped, loading, ready, idle and problem states remain distinct and do not rely on color alone.
- **GUI-4 · P1** As a Mac user I can use light/dark appearance and native keyboard controls, and all panes remain usable on a constrained window. Japanese and English copy cover new controls; languages with no new translations use English fallback. macOS 15 minimum remains.
- **GUI-5 · P1** As a tester I receive an unpublished Apple Silicon DMG with exact source revision and checksum. No install over current app, login item changes, push or deploy during QA.

Not in scope: model/runtime behavior, API and persistence contracts, changing permissions, new monitoring features, or release publication.
