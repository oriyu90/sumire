# Known limitations — v0.1.0-alpha.12 (local candidate)

State of the alpha as recorded from the repository, not from intentions.
Each item is a gap between the product description and what is verified to
work. Do not treat an item as fixed until it is checked on a real Mac with
the real model.

## Not implemented

- **Separate N-gram offload storage.** The plan's N-gram/sidecar design
  (plan §9) has no implementation in `sumire/runtime/` yet.
- **KV-cache quantization.** No QSA/KV quantization path in the distribution
  worker yet.
- **Web admin UI.** Not a product feature (upstream surface exists only in
  the legacy dev server).
- **Quantization creation.** sumire runs pre-quantized models; it does not
  create quantizations (upstream feature).
- **Update signing pipeline.** Release CI with Developer ID signing,
  notarization, and the signed update manifest is not in place; builds are
  ad-hoc signed and unnotarized. This alpha does not install updates
  automatically; check the project's GitHub Releases manually.

## Unverified

- **Login and icon rendering across OS versions.** Login launch is optional and may require approval from macOS; actual logout/login has not been exercised. The macOS 26+ icon contains both light and dark assets, and macOS 15 uses the static light fallback. The alpha.11 assets were rendered and verified in the bundle, but live Dock/Finder appearance switching and macOS 15 hardware testing were not performed.
- **End-to-end coverage.** Clean first launch on a separate user, a full download from an empty model folder and long-duration stability are not qualified by the alpha.11 packaging and automated suites.

- **The output budget is not a benchmark.** The standard budget is the effective context minus the tokenized input. A configured custom answer limit can lower that further. Accepting a large requested budget does not qualify generating that many tokens. An explicit limit that does not fit is rejected without trimming the input.

- **Long context throughput and memory.** Both pinned checkpoints declare
  1,048,576 text positions. The configurable ceiling is not a guarantee that
  a particular Mac can prefill a full window. On the 64 GB M1 Max, oQ2.5e
  with MTP off and a 1,024-token prefill chunk processed 262,143 input tokens
  and produced one token in 843 seconds. Full-window inference at 1,048,576
  tokens has not been tested. Prefill time and memory grow with input length,
  and concurrent requests compound the cost. The setting counts
  the formatted prompt and requested output together. The waiting queue has
  a separate, conservative estimated-input budget; a request that can run while
  idle may be rejected as queue-full while another generation is running.

- **Hardware and setup scope.** Official oQ4e and oQ2.5e text inference
  were exercised on an M1 Max with 64 GB. Download and existing-folder setup verify the
  pinned revision's files. These tests do not certify other macOS versions,
  hardware, or models.
- **96 GB-class Mac RAM mode.** Setup offers resident Qwen4 N-gram tables
  on machines with at least 96 GiB of physical RAM. The threshold and mmap
  fallback were tested, but a real resident-mode model load was not tested
  on a 96 GiB-class Mac. This is not the separate N-gram disk layout from §9.
- **LAN.** Loopback is the default. Explicit LAN mode listens on all IPv4
  interfaces with a required API key and without TLS. Do not expose it to
  the Internet. Cross-device LAN access was not exercised on the QA network.
- **External SSD storage flows.** Supported in the design (plan §30.2);
  not yet exercised end-to-end in the alpha.

## Incomplete

- **Localization.** First-run setup supports the six locale variants.
  Some menu items and settings still fall back to English.
- **API compatibility.** Authenticated text Chat Completions, Completions,
  Messages and stateless Responses were exercised with real oQ4e in JSON
  and SSE modes. The current development build adds function tools, images and
  sampled MP4 video to Chat Completions only. Tool execution remains the client's
  responsibility. Strict schemas, remote media, audio, native video-temporal
  attention, custom stop sequences and persisted response state are not supported.
- **Uninstall boundary.** The development build can move the app and its local
  data to the Trash and optionally include verified managed models. Imported
  originals and unmarked external downloads are left alone. The release-only
  Trash/Keychain/login actions were not exercised against an installed app.
- **Hot/SSD cache and concurrency.** The text prefill snapshot cache is
  available with MTP OFF. It reuses prefixes at 128-token boundaries, not
  ongoing generation state. The SSD limit applies to all saved snapshots across
  models; older entries can be evicted. Disabling SSD stops using it but leaves
  existing snapshots. MTP ON uses one active generation at a time and does not reuse
  these snapshots. Increasing concurrent requests raises memory use and is
  not a throughput guarantee.
- **MTP.** Both models can run with their embedded draft head when explicitly
  enabled. OFF is the default. Setup requires an output limit of at least 8
  tokens for the MTP verification probe. Three deterministic text fixtures matched
  between OFF and ON for each model on the M1 Max, with actual draft calls in ON mode. This
  does not establish general equivalence, speedups, or compatibility with
  other variants, sampling settings, or future KV codecs.
- **Source vs. distribution.** The repository retains the legacy development
  server and upstream app directories. The distribution app uses
  `sumire/runtime/` and `apps/sumire-mac`, not the legacy server or web UI.

## Distribution caveats

- Ad-hoc signed, not notarized: first launch needs manual approval
  (System Settings → Privacy & Security).
- Model weights are not in the repo or DMG. Setup downloads the chosen
  official model or references its existing local files in place. The original
  folder must remain readable and at the same location. A network error keeps
  verified files for retry; explicitly cancelling removes unfinished data written
  during the current attempt and leaves completed model downloads intact. When using
  another volume, macOS may also need temporary local space for one download shard.
  Only one model loads at a time; with MTP OFF it can serve multiple
  configured generation requests by interleaving them on one inference thread.
