# Third-Party Notices

sumire is derived from the same product line as
[jundot/omlx](https://github.com/jundot/omlx) at tag **v0.8.5** (base commit
`318f6c65e1ba74772233e67b0c0e1b094f5ba96c`, recorded in
[`upstream.lock.json`](upstream.lock.json)) and keeps its **Apache-2.0**
license, with modifications. Upstream copyright, the Apache-2.0 `LICENSE`,
and third-party license notices are preserved; see
[LICENSE](LICENSE) and [docs/decisions/0001-fork-with-history.md](docs/decisions/0001-fork-with-history.md).

## Upstream license notice

The upstream project (oMLX by Junkim Kim and contributors) is licensed under
the Apache License, Version 2.0. sumire reproduces the upstream source with
renames (`omlx` → `sumire`, `apps/omlx-mac` → `apps/sumire-mac`), removed
web/admin surfaces from the distribution build, and product-specific
configuration, logging, paths, and update contracts. The changes are tracked
in the repository history and `upstream.lock.json`.

## Runtime and major dependencies

Versions below are taken from [`upstream.lock.json`](upstream.lock.json) and
[`pyproject.toml`](pyproject.toml). Where a dependency is pinned by a git
commit or an open range, that exact form is recorded — no resolved version is
invented.

| Dependency | Version / pin | Source of record | License (SPDX) |
|---|---|---|---|
| CPython (embedded runtime) | 3.11.10 (`cpython-3.11` layer) | `upstream.lock.json`, `packaging/venvstacks.toml` | PSF-2.0 |
| [MLX](https://github.com/ml-explore/mlx) | `mlx==0.32.5` | `pyproject.toml`, `upstream.lock.json` | MIT |
| [mlx-lm](https://github.com/ml-explore/mlx-lm) | git `ml-explore/mlx-lm@0d4d3d04f8ab7ce4a51e7209e8615755a48ba94d` | `pyproject.toml`, `upstream.lock.json` | MIT |
| [mlx-vlm](https://github.com/Neywa-Labs/mlx-vlm) | git `Neywa-Labs/mlx-vlm@36494b42c7676081aa3c14878b3175b90c2fedf4` | `pyproject.toml`, `upstream.lock.json` | MIT |
| [mlx-embeddings](https://github.com/Blaizzy/mlx-embeddings) | git `Blaizzy/mlx-embeddings@32981fa4e8064ed664b52071789dd18271fe4206` | `pyproject.toml` | MIT |
| [transformers](https://github.com/huggingface/transformers) | `>=5.25.0,<5.26` (lock records 5.25.1) | `pyproject.toml`, `upstream.lock.json` | Apache-2.0 |
| [huggingface-hub](https://github.com/huggingface/huggingface_hub) | `>=1.19.0` | `pyproject.toml` | Apache-2.0 |
| [tokenizers](https://github.com/huggingface/tokenizers) | `>=0.19.0` | `pyproject.toml` | Apache-2.0 |
| [FastAPI](https://github.com/fastapi/fastapi) | `>=0.108.0` | `pyproject.toml` | MIT |
| [uvicorn](https://github.com/encode/uvicorn) | `>=0.23.0` | `pyproject.toml` | BSD-3-Clause |
| [PyAV](https://github.com/PyAV-Org/PyAV) | `av==18.1.1` | `packaging/runtime-requirements.lock` | BSD-3-Clause (the wheel also includes FFmpeg libraries) |
| [numpy](https://github.com/numpy/numpy) | `>=1.24.0,<2.4` | `pyproject.toml` | BSD-3-Clause |
| [Jinja2](https://github.com/pallets/jinja) | `>=3.1.6` | `pyproject.toml` | BSD-3-Clause |
| [PyYAML](https://github.com/yaml/pyyaml) | `>=6.0` | `pyproject.toml` | MIT |
| [psutil](https://github.com/giampaolo/psutil) | `>=5.9.0` | `pyproject.toml` | BSD-3-Clause |
| [sentencepiece](https://github.com/google/sentencepiece) | unpinned (range-free pin in `pyproject.toml`) | `pyproject.toml` | Apache-2.0 |
| [tiktoken](https://github.com/openai/tiktoken) | unpinned (range-free pin in `pyproject.toml`) | `pyproject.toml` | MIT |
| [rich](https://github.com/Textualize/rich) | `>=13.0.0` | `pyproject.toml` | MIT |
| [tqdm](https://github.com/tqdm/tqdm) | `>=4.66.0` | `pyproject.toml` | MPL-2.0 / MIT |
| [regex](https://github.com/mrabarnett/mrab-regex) | unpinned (range-free pin in `pyproject.toml`) | `pyproject.toml` | Apache-2.0 / Unicode-DFS |
| [jsonschema](https://github.com/python-jsonschema/jsonschema) | `>=4.0.0` | `pyproject.toml` | MIT |

The complete dependency set (including `mistral-common`, `httpx`, `requests`,
`itsdangerous`, `socksio`, `ddgs`, `tabulate`, `setproctitle`,
`python-multipart`, `protobuf`, and optional extras) is defined in
[`pyproject.toml`](pyproject.toml); the distribution build resolves it through
[`packaging/build.py`](packaging/build.py) and
[`packaging/venvstacks.toml`](packaging/venvstacks.toml).

## Models

Model weights are not redistributed in this repository. sumire downloads two
pinned snapshots from Hugging Face at setup time:

- `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp` (verified revision
  `b1d7aca0dc5f401bf07da858244b37766b6a3d4d`)
- `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp` (revision pending
  verification)

See [`profiles/models/`](profiles/models/) for the recorded manifests. Model
licenses are stated by the upstream model repositories on Hugging Face.

## NOTES

Upstream oMLX ships no separate `NOTICE` file; none is added here. Upstream
copyright and Apache-2.0 notices in source headers (SPDX identifiers) are
preserved as-is.
