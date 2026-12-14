# 0008. Chat Completions tool and media input boundary

- Status: accepted (in force in the local development candidate; not installed to production)
- Date: 2026-12-10

## Context

Clients such as OpenCode 2.x need function tools and image/video input over
`/v1/chat/completions`. sumire is a local single-user server, but the surface
must stay auditable (ADR 0002/0004) and must never execute client-defined
logic or fetch remote content (ADR 0005/0006 spirit: fixed trust boundary).

## Decision

- **Tools are request-local data.** `sumire/runtime/chat_tools.py` validates
  definitions, history, and streamed `<tool_call>` output, assigns call IDs, and
  never dispatches or executes anything; the client sends results back as
  `tool` messages. `strict: true` schemas are rejected with a clear error.
- **Media enters only as bounded base64 data URLs** (PNG/JPEG/WebP images;
  H.264/HEVC MP4 up to 30 s sampled to at most 8 timestamped frames rendered
  as images). Hard caps: 8 media parts, 12 MiB decoded bytes, 4096 vision
  tokens, per-frame and pixel limits. HTTP URLs, local paths, animated
  images, audio, and native frame-between-frames video are unsupported.
- Media requests bypass MTP and the text prompt cache and use the ordinary
  VLM decoder; text/tool requests keep the configured MTP/cache path.
- The Qwen4 tool scaffold is rendered from the pinned template contract in
  `qwen4_text.py`; checkpoint Python code is never imported at runtime.

## Alternatives considered

- A server-side tool registry with allowlisted built-ins: rejected for this
  alpha; it moves client policy into sumire and grows the attack surface.
- Accepting remote media URLs: rejected; the server must not fetch arbitrary
  network content (SSRF/trust boundary).

## Consequences

- `chat_tools.py`, `chat_media.py`, `text_api.py`, `server.py`, and the
  vendored Qwen4 preprocessor implement the surface; `contracts/api-routes.json`
  gains no new routes.
- `docs/opencode.ja.md` documents the provider config and the video API
  difference (OpenCode attachments do not carry video today).
