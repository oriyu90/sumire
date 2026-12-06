#!/usr/bin/env python3
"""Opt-in Apple Silicon probe with an existing local oQ4e checkpoint.

Run from an independent Python environment with the pinned MLX stack:
    python -m scripts.smoke_qwen4_text /path/to/local/model
Use an APFS clone or a disposable model copy for the smoke test.
"""

import argparse
import os
import re
from pathlib import Path

from sumire.runtime.qwen4_text import Qwen4TextModel, Qwen4Tokenizer


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    args = parser.parse_args()
    path = args.model.resolve(strict=True)
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"

    # The first numeric code block in the checkpoint's reference documentation
    # is the published segmented chat fixture, including a literal <think>.
    reference = (path / "README-tokenizer.md").read_text(encoding="utf-8")
    matches = re.findall(r"^\s*([0-9]+)\s+'", reference, flags=re.MULTILINE)
    fixture = [int(token) for token in matches[:36]]
    if len(fixture) != 36 or fixture[-4:] != [248045, 74455, 198, 248068]:
        raise ValueError("Cannot locate the Qwen4 reference token sequence")
    tokenizer = Qwen4Tokenizer(path)
    encoded = tokenizer.encode_chat([
        {"role": "user", "content": "Write a Python function to merge two sorted linked lists. <think>"},
    ], reasoning="high")
    if encoded != fixture:
        raise RuntimeError("Qwen4 token IDs differ from the published reference")
    print("Qwen4 tokenizer: exact reference token match", flush=True)

    model = Qwen4TextModel(path)
    prompt = [{"role": "user", "content": "What is 1 + 1? Answer with only the number."}]
    answer = "".join(model.generate(model.tokenizer.encode_chat(prompt), max_tokens=12, temperature=0)).strip()
    if answer not in {"2", "2."}:
        raise RuntimeError(f"Unexpected inference output: {answer!r}")
    print(f"Qwen4 text generation (MTP off): {answer}")


if __name__ == "__main__":
    main()
