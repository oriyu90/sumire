# Known limitations — v0.1.0-alpha.1

State of the alpha as recorded from the repository, not from intentions.
Each item is a gap between the product description and what is verified to
work. Do not treat an item as fixed until it is checked on a real Mac with
the real model.

## Not implemented

- **Separate N-gram offload storage.** The plan's N-gram/sidecar design
  (plan §9) has no implementation in `sumire/runtime/` yet.
- **KV-cache quantization.** No QSA/KV quantization path in the distribution
  worker yet.
- **Full-deletion helper.** No dedicated uninstall helper in
  `apps/sumire-mac/Sources`; removal of sumire-owned data is manual at this
  stage.
- **Web admin UI.** Not a product feature (upstream surface exists only in
  the legacy dev server).
- **Quantization creation.** sumire runs pre-quantized models; it does not
  create quantizations (upstream feature).
- **Update signing pipeline.** Release CI with Developer ID signing,
  notarization, and the signed update manifest is not in place; builds are
  ad-hoc signed and unnotarized. This alpha does not install updates
  automatically; check the project's GitHub Releases manually.

## Unverified

- **Setup and inference scope.** A local oQ4e checkpoint has been imported
  through the native debug app's setup window on the M1 Max, and the embedded
  worker generated a real authenticated text response. The worker in a
  mounted release candidate also passed the real-model smoke test. Those
  tests do not certify other macOS accounts, versions, hardware, or models.
  Automatic model download and Hugging Face hash verification are not part of
  the current alpha setup.
- **oQ2.5e-mtp variant.** Profile exists with
  `status: pending_verification`; revision and size undetermined.
- **96 GB-class Mac RAM mode.** Profiles/budgets target the 64 GB M1 Max
  development baseline; behavior on 96 GB+ machines is unverified.
- **External SSD storage flows.** Supported in the design (plan §30.2);
  not yet exercised end-to-end in the alpha.

## Incomplete

- **Localization.** The plan's six locale variants are not complete.
- **API compatibility.** Authenticated text Chat Completions, Completions,
  Messages and stateless Responses were exercised with real oQ4e in JSON
  and SSE modes. This is a text-only subset, not complete OpenAI or Anthropic
  API conformance. Tools, multimodal input, custom stop sequences and
  persisted response state are not supported.
- **MTP.** oQ4e can run with its embedded draft head when explicitly enabled.
  OFF is the default. Three deterministic text fixtures finished identically
  in OFF and ON modes on the M1 Max, with actual draft calls in ON mode. This
  does not establish general equivalence, speedups, or compatibility with
  other variants, sampling settings, or future KV codecs.
- **Source vs. distribution.** The repository retains the legacy development
  server and upstream app directories. The distribution app uses
  `sumire/runtime/` and `apps/sumire-mac`, not the legacy server or web UI.

## Distribution caveats

- Ad-hoc signed, not notarized: first launch needs manual approval
  (System Settings → Privacy & Security).
- Model weights (~35 GB for oQ4e-mtp) are not in the repo or DMG. Setup
  takes an existing local checkpoint folder; it copies data files into
  sumire-owned storage without altering the source.
