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
  ad-hoc signed and unnotarized, and update checks are disabled while the
  GitHub owner identity is unset at build time (ADR 0006).

## Unverified

- **End-to-end inference with the real model.** The runtime server has a
  stub mode; a full download → load → generate cycle on device is not yet
  verified.
- **oQ2.5e-mtp variant.** Profile exists with
  `status: pending_verification`; revision and size undetermined.
- **96 GB-class Mac RAM mode.** Profiles/budgets target the 64 GB M1 Max
  development baseline; behavior on 96 GB+ machines is unverified.
- **External SSD storage flows.** Supported in the design (plan §30.2);
  not yet exercised end-to-end in the alpha.

## Incomplete

- **Localization.** Target is 6 locales (en/ja/zh/pt among them); not
  complete. `README.fr.md`, `README.it.md`, `README.ko.md` are inherited
  upstream documents awaiting rewrite.
- **Legacy surface migration.** `sumire/server.py`, the Makefile `app`
  target, and upstream legacy directories (`apps/omlx-mac`, `apps/omlx-web`)
  still carry the upstream shape; the distribution path is
  `sumire/runtime/` + `apps/sumire-mac`.

## Distribution caveats

- Ad-hoc signed, not notarized: first launch needs manual approval
  (System Settings → Privacy & Security).
- Model weights (~35 GB for oQ4e-mtp) are not in the repo or DMG; they are
  downloaded at setup into sumire-owned storage.
