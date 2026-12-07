# sumire

A standalone macOS menu bar app for local Qwen4 text inference on Apple Silicon. It ships its own Python and MLX runtime and does not require an oMLX installation.

[日本語](README.ja.md) · [中文](README.zh.md) · [Português](README.pt.md) · [GitHub Releases](https://github.com/oriyu90/sumire/releases)

## Install the alpha

1. Place the Apple Silicon test DMG and its SHA-256 file in the same directory. For alpha.12, run `shasum -a 256 -c sumire-0.1.0-alpha.12-arm64.dmg.sha256` in that directory.
2. Open the DMG, drag **sumire** to **Applications**, and launch it. The app is **ad-hoc signed, not Developer ID signed or notarized**. macOS may block the first launch. If you trust the download, use **System Settings → Privacy & Security → Open Anyway** if offered. Do not disable Gatekeeper.
3. On first launch, choose a display language. The choice is saved when setup finishes.
4. In setup, choose [oQ4e-mtp (35.2 GB)](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp) or [oQ2.5e-mtp (27.8 GB)](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp). Use **Choose Model Folder…** to choose an empty download location or to use a supported model in place without copying the weights. Custom downloads are stored under `sumire-models` inside the selected folder. No Hugging Face account is required.
5. Select **Download and Continue**. While the model downloads, review generation, context and prefill, caching, admission, and the local API on dedicated pages without collapsed groups. Choose generation defaults, prefill limits, caching, concurrency and queue limits, API binding, port and key, as well as MTP (default **OFF**) and auto-start. You can retry a failed download without losing your choices. Select **Finish Setup** to run the local generation test and save your settings once the download is ready. **Cancel** discards the draft and returns to language selection without deleting an existing or fully downloaded model.

The app targets macOS 15 or later on Apple Silicon. Real inference and DMG checks were run on a MacBook Pro with M1 Max, 64 GB, and macOS 27.0.1; older OS versions and other hardware were not qualified by those tests.

The setup sidebar shows your current step and what's left. After setup, open **Settings…** from the sumire menu bar icon or press **⌘,** when sumire is active.

The alpha.11 violet pixel-art app icon has a pale-blue light rendition and a black dark rendition on macOS 26+, with a static light fallback on macOS 15.

## Startup and memory

Setup and **Settings → Startup** separate opening sumire at macOS login (off by default), starting the local service when sumire opens (on by default), and unloading the model when unused. macOS may ask you to enable the login item in System Settings. Set idle unload to `0` (default) to keep the model in memory, or try 15 minutes to free memory for other apps. An answer in progress is not interrupted. The API stays on; the next generation reloads the same model. The idle setting takes effect on the next service start.

## Connect

The default base URL is `http://127.0.0.1:8124/v1`, model ID `oq4e` or `oq2_5e`, depending on your choice. Copy the local API key from **Settings → Connection**. The text subset includes Chat Completions, Completions, Messages and stateless Responses, in JSON and SSE. `/health` and `/v1/models` are also available. Not all OpenAI or Anthropic options are supported.

```bash
curl http://127.0.0.1:8124/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"oq4e","messages":[{"role":"user","content":"Hello!"}]}'
```

sumire stays in the menu bar when Settings closes and does not appear in the Dock. Use **Connect Another App…** for connection instructions or **Status and Troubleshooting…** for recovery steps.

Settings cover startup, model folder, MTP, API port and connection details, and worker status. Port and MTP changes take effect at the next worker start. The app does not keep a text transcript. Optional SSD caching retains prompt-derived prefill state on disk; disabling it does not erase existing files. Hot/SSD caching and more than one concurrent generation are available with MTP off. N-gram residency requires at least 96 GB of unified memory. LAN access is off by default; it uses authenticated HTTP without TLS and should be limited to trusted networks.

The total context limit includes the formatted input and the requested output budget. Both supported Qwen4 35B checkpoints declare a 1,048,576-token text window. The settings accept 262,144 to 1,048,576 and default to 262,144. Older windows below that minimum are raised on load. Change the limit in setup or **Settings → Generation → Context Window**, then restart the worker. `/v1/models` reports the active `context_window`. The checkpoint's maximum is not a guarantee of usable length on every Mac.

By default the answer can use the entire context left after the formatted input. Unversioned answer caps of 4,096 or 131,072 migrate from the previous defaults; other caps and newly saved custom limits are retained. To set a smaller answer cap, edit **Settings → Generation → Answer Length**, save and restart the server. An explicit request exceeding the remaining context or custom cap is rejected without trimming the prompt.

## Scope and support

This is a **Qwen4 text-only alpha** with one active model at a time. It does not yet support tool calls, multimodal input, KV-cache quantization, separate N-gram storage, automatic updates, or a full removal helper. See [known limitations](docs/release/known-limitations.md) and [build instructions](packaging/README.md).

Maintainer: **Yuki_Orita** · [Discord](https://discord.gg/x7KXhNTD8M) · [X](https://x.com/InovateofRIZI)

## Development

[Maintenance runbook](docs/development/maintenance.ja.md) · [alpha.12 specification](specs/alpha12-reliability/spec.md) · [Optimization and QA plan](specs/alpha11-baseline/plan.md) (Japanese)

## License

Derived from [jundot/omlx v0.8.5](https://github.com/jundot/omlx), with changes. The upstream Apache-2.0 license and notices are preserved: [LICENSE](LICENSE), [third-party notices](THIRD_PARTY_NOTICES.md), [upstream pin](upstream.lock.json).
