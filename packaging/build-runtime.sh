#!/usr/bin/env bash
# Build the independent, relocatable sumire embedded runtime on macOS arm64.
# Usage: bash packaging/build-runtime.sh /absolute/path/to/new/export
set -euo pipefail

[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || { echo 'macOS arm64 required' >&2; exit 2; }
[ "$#" -eq 1 ] && [[ "$1" = /* ]] || { echo 'An absolute export path is required' >&2; exit 2; }
EXPORT="$1"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
UV="${UV:-uv}"
PYTHON_VERSION=3.11.15
SITE_REL=framework-mlx-base/lib/python3.11/site-packages

# Reject an existing destination. Never build over a previous candidate.
mkdir "$EXPORT"
"$UV" python install "$PYTHON_VERSION" --no-bin
PYTHON="$("$UV" python find --managed-python "$PYTHON_VERSION")"
RUNTIME="$("$PYTHON" -c 'import sys; print(sys.base_prefix)')"
cp -R "$RUNTIME" "$EXPORT/cpython-3.11"
mkdir -p "$EXPORT/$SITE_REL"
"$UV" pip install --python "$PYTHON" --target "$EXPORT/$SITE_REL" --no-deps \
    -r "$HERE/runtime-requirements.lock"
PYTHONHOME="$EXPORT/cpython-3.11" PYTHONPATH="$REPO:$EXPORT/$SITE_REL" HF_HUB_OFFLINE=1 \
    "$EXPORT/cpython-3.11/bin/python3.11" -B -s -c '
import av, fastapi, jsonschema, uvicorn
from sumire.patches.mlx_vlm_qwen4_exp_compat import apply_mlx_vlm_qwen4_exp_compat_patch
assert apply_mlx_vlm_qwen4_exp_compat_patch()
print("Independent sumire runtime imports passed")'
