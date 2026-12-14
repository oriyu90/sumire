# Changelog

Versions follow [SemVer](https://semver.org/) independently of upstream oMLX.

## v0.1.0-alpha.13 (first public release)

- Chat Completions accepts function tools and image/short-video input. Tools are
  request-local data the client executes; media enters only as bounded base64
  data URLs (PNG/JPEG/WebP; MP4 up to 30 s sampled to at most 8 timestamped
  frames) and bypasses MTP and the text prompt cache.
- The menu-bar dashboard reports request counts and decode/prefill rates for
  the last 24 hours from 1-minute in-RAM buckets; nothing is written to disk.
- Uninstall moves only verified ownership targets to the Trash, preserves
  imported original models, and re-verifies each target before its move.
- Quitting the app (or uninstalling) gives the worker the same 15-second grace
  as a manual stop, so the runtime exits cleanly instead of being killed.
- Setup, dashboard, and settings now reflect a model-location change
  immediately; the previous build kept the stale folder until relaunch.

## v0.1.0-alpha.12 (unpublished)

- Use the space left in the Qwen4 input/output window by default, with no separate fixed answer cap. The configurable window starts at 262,144 tokens and goes up to the checkpoints' 1,048,576-token limit. Unversioned 4,096/131,072 answer defaults and smaller context windows are upgraded on load; other custom answer caps are retained. An explicit request that cannot fit is rejected without trimming the prompt.
- Release the inference slot when a client disconnects during a non-streaming request or before its first streaming frame. The wait-queue timeout is not a generation deadline.
- Keep sumire in the menu bar, not the Dock. The menu can reopen setup, start/stop/restart the service, show connection instructions, copy each connection value and open troubleshooting. Closing Settings does not quit sumire.
- Supervise worker recovery with a bounded backoff. Manual stop cancels a pending restart; worker replacement waits for the original process to exit. Startup failures show a next step rather than repeated alerts.

## v0.1.0-alpha.11 (unpublished)

- Use the supplied violet pixel art as the app icon. The default background is pale blue; the macOS dark rendition uses black. Older icon surfaces retain a static pale-blue fallback. The menu bar status symbol is unchanged.

## v0.1.0-alpha.10 (unpublished)

- Rebuilt the macOS interface using [BAMA mac-design](docs/DESIGN.md): the setup assistant shows every step alongside the current page, Settings organizes existing controls by topic, and the status menu groups service, connection, and monitoring commands.
- Setup continues to validate before saving; the API, model configuration and supported macOS versions are unchanged. Open Settings with Command-comma while sumire is active.

## v0.1.0-alpha.9 (unpublished)

- Optionally open sumire at macOS login, independently of starting the local service when sumire opens. The OS login item can require approval in System Settings.
- Keep the model loaded by default, or release it after 1–1,440 minutes without inference. The API stays available and reloads the same model on the next authenticated generation request. Settings apply on the next service start.
- Setup shows what numeric values change, their units and ranges, and starting points you can leave unchanged.

## v0.1.0-alpha.8 (unpublished)

- Review setup in dedicated pages without collapsed groups. Model acquisition continues while you configure; setup runs the authenticated check only after final confirmation.
- Both pinned Qwen4-35B-A3B variants declare a 1,048,576-token text window. Configure a total input-plus-output budget up to that limit in setup or Settings → Generation. New configurations default to 262,144 tokens; existing saved values are preserved.
- `/v1/models` reports the configured effective window and the model limit separately. Over-budget requests report the token counts and are rejected before inference.

## v0.1.0-alpha.7 (unpublished)

- With MTP OFF, enable Hot and SSD prompt caches independently and configure capacity and entry limits in setup or under Settings → Generation. Saved settings apply on the next worker start; existing cache preferences carry over.

## v0.1.0-alpha.6 (unpublished)

- Check the selected folder for a compatible model before downloading, including model collections and managed download layouts. Keep downloading while editing later setup steps.
- Set the generation defaults, admission and queue limits, prefill chunk and context, N-gram residency (96 GiB+), and bounded Hot/SSD prompt snapshots (MTP OFF). With MTP OFF, up to four configured generations share the model and interleave on one inference thread.
- Configure the API port and optional IPv4 LAN access, keep or generate a key, or enter your own key. The setup checks authenticated inference before saving preferences; key values are stored separately in Keychain.

## v0.1.0-alpha.5 (unpublished)

- Download and Continue opens separate Generation and Startup, Local API Connection, and Review screens without blocking on model acquisition. Progress remains visible; a failed download can be retried without losing choices.
- Choose MTP, worker auto-start on future launches, and the local API port. Invalid or occupied ports are caught before review. The main Settings window cannot save around the first-run wizard.
- Distinguish model loading/failure from API process status after setup, and show the actual API base URL in Connection settings. Invalid saved ports are reported rather than failing silently.
- Open model setup again from Settings to change the installed model or its storage location. Keep the old configuration during acquisition; save the new one only after the probe passes. MTP ON setup verifies actual draft calls.

## v0.1.0-alpha.4 (unpublished)

- Start the model download and continue choosing settings; finalize automatically after the download and inference check.
- Choose an existing checkpoint or an empty folder. Downloads in a selected folder go under `sumire-models`; the worker uses that location after relaunch.
- Cancel returns to the first screen without saving the draft. A completed download can be reused; existing models are not deleted.

## v0.1.0-alpha.3 (unpublished)

- First launch starts with a saved display-language choice; the setup UI is available in six locales.
- Select a supported existing model folder and run from its original files. sumire checks the official hashes and creates references only, with no weight copy or download.

## v0.1.0-alpha.2 (unpublished)

- Native setup can fetch either official studio-rizi Qwen4 variant without a local model folder or a Hub account. Validates pinned sizes and SHA-256, keeps completed files for retry, and preserves optional local import.
- oQ2.5e joins oQ4e for text inference, with MTP opt-in. The configured model is selected at worker startup.
- Stop polling removed upstream stats endpoints. Connection copying uses the actual API base URL; port conflicts no longer try to adopt or terminate an unowned process.

## v0.1.0-alpha.1

- Standalone Apple Silicon menu bar app derived from [oMLX v0.8.5](https://github.com/jundot/omlx). License: Apache-2.0 with modifications.
- Imports a local oQ4e checkpoint without executing checkpoint Python or changing the original. Model weights are not included.
- Own CPython and MLX runtime. Authenticated text generation with JSON and SSE on Chat Completions, Completions, Messages and stateless Responses. Separate model and health routes.
- Native settings for MTP, startup, Dock behavior, port and connection details. oQ4e MTP is opt-in, with OFF as the default.
- No request or conversation history. The app records a small, bounded set of worker fault codes.
- The distribution app is ad-hoc signed and not notarized. This is a prerelease, not a stable release; there is no automatic updater.

See [known limitations](docs/release/known-limitations.md) for omitted or unqualified capabilities.
