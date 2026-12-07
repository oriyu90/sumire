# sumire macOS GUI

## Design plan

Source: [BAMA / mac-design](https://github.com/daveebbelaar/bama/tree/22dc792ea040a35270c219c669f626594267aa1f/skills/design/mac-design), release 1.1.1, retrieved 2026-12-07. Product baseline `4935940099f6a2c2740239148bd1d6341361ac23`. macOS 15 minimum remains unchanged; system controls adopt the current OS's appearance without explicit glass.

1. **Archetype.** A menu-bar utility with a native command menu, a separately openable Settings window, and a guided first-run/model-switch assistant. Keep AppKit window controls, SF Symbols, system typography and semantic colors. No extra decorative chrome.
2. **Information architecture.** The assistant has a read-only step rail plus exactly one page of editable choices and a stable Back/Continue/Finish footer. The settings workspace uses a grouped native sidebar for its many existing destinations, with clear pane headings and native controls. Status menu puts service and connection actions first, deeper diagnostics/monitor controls later. The rail does not bypass validation.
3. **Command map.** Return continues or finishes and Escape cancels the assistant. Command-comma opens Settings when sumire is active. Closing a window leaves the app in the menu bar; the Dock icon never appears. The status menu exposes setup, start/stop/restart, connection instructions and copying, model/settings, diagnostics and quit. Maintenance and the release link remain in Settings. Commands that cannot run in a state remain visible but unavailable where appropriate.
4. **Empty and waiting states.** First launch asks for language; the model page distinguishes existing files, downloading and missing files. The settings service status distinguishes stopped, starting, model ready, idle and failure. No action implies a server/model is ready if it is not. Review never prints an API key.
5. **Feeling.** Calm control: alignment, plain Japanese instructions, native focus, one primary action, and little or no custom motion. Keep recommendations/units visible and keep downloads independent from navigation.

Settings retains the addressable window scene instead of BAMA's small-app tabbed Settings template: the existing accessory app opens it and deep-links to panes via its window route. Use the native sidebar pattern for this larger set of panes. Transactional settings retain explicit save/restart or confirmation when changing a listener, replacing credentials or validating a draft; changing focus never silently performs those operations.

### Review matrix

| Surface | Verify on MacBook | Retain from alpha.9 |
| --- | --- | --- |
| Setup assistant | Language changes immediately; step number and headings stay visible; Return and Escape; resize down; light/dark | Validation gates, installed-model discovery, download while editing, review before saving |
| Settings | One window, sidebar navigation, menu deep links, light/dark, compact width, Command-comma | Defaults, validation and save semantics, next-launch/next-worker timing, recovery and logs |
| Status menu and recovery | One status icon from first launch; text for ready, idle, failure, and recovery; help in diagnostics | Service controls, connection deep links, explicit quit |

The assistant's rail is a read-only progress summary, not a selectable sidebar. See the [acceptance criteria](../specs/native-gui/spec.md) for requirements that should remain testable independently of appearance.
