<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-rounded-dark.svg" width="140">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/icon-rounded-light.svg" width="140">
    <img alt="sumire" src="docs/images/icon-rounded-light.svg" width="140">
  </picture>
</p>

<h1 align="center">sumire</h1>
<p align="center"><b>A menu bar app for local Qwen4 inference on your Mac</b><br>LLM inference with MLX, managed entirely from the menu bar.</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License">
  <img src="https://img.shields.io/badge/platform-Apple%20Silicon-black?logo=apple" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/OS-macOS%2015%2B-lightgrey" alt="macOS 15+">
</p>

<p align="center">
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh.md">中文</a> ·
  <a href="README.pt.md">Português</a>
</p>

**sumire** is a standalone macOS menu bar app (no Dock icon) that runs
[Qwen4-35B-A3B](https://huggingface.co/studio-rizi) locally with
[MLX](https://github.com/ml-explore/mlx) and exposes an OpenAI-compatible API.
It is a separate product derived from [oMLX](https://github.com/jundot/omlx)
v0.8.5 — see [License](#license) below.

## Models

sumire supports exactly two model variants, both from
`studio-rizi` on Hugging Face:

| Variant | Repository | Status | Size |
|---|---|---|---|
| **oQ4e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp` | Official, verified revision | ~35 GB |
| **oQ2.5e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp` | **Unverified** (revision pending) | — |

Both variants include MTP (multi-token prediction). The model is downloaded on
first setup and stored under sumire's own application-support directory;
sumire does not read or write oMLX's data, caches, or models.

## Requirements

- Apple Silicon Mac
- macOS 15 or later
- ~35 GB free disk for the oQ4e-mtp model (plus cache space)

The development baseline is a MacBook Pro with M1 Max / 64 GB.

## Install

1. Download `sumire-<version>-arm64.dmg` from
   [GitHub Releases](https://github.com/oriyu90/sumire/releases).
2. Open the DMG and drag **sumire** into your **Applications** folder.
3. Launch sumire from Applications.

sumire appears in the **menu bar** only — there is no Dock icon and no main
window until you open Settings from the menu bar icon.

> **First launch:** alpha builds are **ad-hoc signed and not notarized** (no
> Developer ID signing, no notarization yet). The first time you open the app,
> macOS may block it. Allow it once via **System Settings → Privacy & Security**
> ("Open Anyway"), or right-click the app in Applications and choose **Open**.

## Connect

sumire serves an OpenAI-compatible API on:

```
http://127.0.0.1:8124/v1
```

The API key is generated during setup. Because sumire has no Dock icon, you
copy the key from the app's **Settings → Connection** pane (menu bar icon →
Settings).

```bash
curl http://127.0.0.1:8124/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "oq4e",
    "messages": [{"role": "user", "content": "Hello!"}]
  }'
```

Any OpenAI-compatible client works: point its base URL at
`http://127.0.0.1:8124/v1` and use the key from Settings.

## Settings

Open settings from the menu bar icon. The settings UI covers:

- **General** — language, launch behavior
- **Model & storage** — model variant, download/import, storage location
  (including an external SSD volume)
- **Memory** — inference memory budget
- **Cache** — prefix cache and cache storage
- **Generation** — MTP **OFF / ON** and sampling-related generation settings
- **Connection** — API endpoint, port, and the API key (copy from here)
- **Status & maintenance** — runtime status, logs/diagnostics, updates, and
  full deletion

## Logging policy

sumire is quiet by design: **during normal operation nothing is written to
disk for logs**. Requests, tokens, prompts, and responses are not saved. Only
failures that need attention are recorded, as small structured events with a
strict size cap (a few MB at most). A bounded manual diagnostic session can be
started from Settings when you need more detail.

## Full deletion

sumire owns its own data directory and can remove everything it created —
models, config, caches, and events — leaving oMLX and the rest of the system
untouched. (In this alpha the dedicated full-deletion helper is not yet
implemented; see [Known limitations](#known-limitations-alpha).)

## Support

- Discord: <https://discord.gg/x7KXhNTD8M>
- X: <https://x.com/InovateofRIZI>

## Known limitations (alpha)

sumire is at the **`v0.1.0-alpha.1`** development stage. Known gaps:

- Separate N-gram offload storage: not implemented
- KV-cache quantization: not implemented
- 96 GB-class Mac RAM mode: unverified
- End-to-end inference with the real model: not yet verified
- oQ2.5e-mtp variant: unverified revision
- Localization: 6 target locales, not complete yet
- Full-deletion helper: not implemented
- No web admin UI and no quantization-creation feature (unlike upstream oMLX)

Details: [docs/release/known-limitations.md](docs/release/known-limitations.md).

## License

sumire is derived from the same product line as
[jundot/omlx](https://github.com/jundot/omlx) **v0.8.5** and keeps its
**Apache-2.0** license, **with modifications**. Upstream copyright and notices
are preserved; the changes are documented in the repository
(`upstream.lock.json`, `docs/decisions/`). See [LICENSE](LICENSE) and
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Distribution builds are ad-hoc signed and not notarized at this stage.
