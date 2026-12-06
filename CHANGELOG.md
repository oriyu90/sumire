# Changelog

Versions follow [SemVer](https://semver.org/) independently of upstream oMLX.

## v0.1.0-alpha.1

- Standalone Apple Silicon menu bar app derived from [oMLX v0.8.5](https://github.com/jundot/omlx). License: Apache-2.0 with modifications.
- Imports a local oQ4e checkpoint without executing checkpoint Python or changing the original. Model weights are not included.
- Own CPython and MLX runtime. Authenticated text generation with JSON and SSE on Chat Completions, Completions, Messages and stateless Responses. Separate model and health routes.
- Native settings for MTP, startup, Dock behavior, port and connection details. oQ4e MTP is opt-in, with OFF as the default.
- No request or conversation history. The app records a small, bounded set of worker fault codes.
- The distribution app is ad-hoc signed and not notarized. This is a prerelease, not a stable release; there is no automatic updater.

See [known limitations](docs/release/known-limitations.md) for omitted or unqualified capabilities.
