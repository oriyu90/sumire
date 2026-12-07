"""Text-only Qwen4 BPE and MLX inference without checkpoint Python imports.

The Qwen4 reference chat protocol distinguishes ordinary text from control
segments. In particular, a literal <think> in user data is not a delimiter.
This adapter deliberately does not implement tool calls or multimodal turns.
"""

from __future__ import annotations

import codecs
import json
from weakref import ref
from pathlib import Path
from typing import Callable, Iterator

from .config_adapter import RuntimeConfig, supports_ngram_ram
from .prompt_cache import PromptCache


_QWEN4_PATTERN = (
    r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+"
    r"|\p{N}| ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"
)
_CONTROLS = {
    "<|endoftext|>": 248044, "<|im_start|>": 248045, "<|im_end|>": 248046,
    "<think>": 248068, "</think>": 248069,
}
_STOP_IDS = {248044, 248046}


class Qwen4Tokenizer:
    def __init__(self, path: Path):
        import tiktoken
        from tiktoken.load import load_tiktoken_bpe

        ranks = load_tiktoken_bpe(str(path / "tiktoken.model"))
        if set(ranks.values()) != set(range(248044)):
            raise ValueError("Invalid Qwen4 BPE rank table")
        config = json.loads((path / "tokenizer_config.json").read_text(encoding="utf-8"))
        added = {int(k): v["content"] for k, v in config["added_tokens_decoder"].items()}
        special = {added.get(i, f"<|reserved_token_{i}|>"): i for i in range(248044, 248320)}
        if len(special) != 276 or any(special.get(name) != i for name, i in _CONTROLS.items()):
            raise ValueError("Invalid Qwen4 control token table")
        self.encoding = tiktoken.Encoding(
            "sumire-qwen4", pat_str=_QWEN4_PATTERN,
            mergeable_ranks=ranks, special_tokens=special,
        )

    def encode_text(self, text: str) -> list[int]:
        return self.encoding.encode_ordinary(text)

    def encode_chat(self, messages: list[dict], *, reasoning: str = "off") -> list[int]:
        if not messages or reasoning not in {"off", "low", "high", "xhigh"}:
            raise ValueError("Invalid Qwen4 conversation")
        ids: list[int] = []

        def scaffold(s: str) -> None:
            ids.extend(self.encoding.encode(s, allowed_special=set(_CONTROLS)))

        turns = [{"role": "system", "content": f"Reasoning effort is set to {reasoning}."}, *messages]
        for turn in turns:
            if not isinstance(turn, dict):
                raise ValueError("Invalid Qwen4 turn")
            role = turn.get("role")
            if role == "developer":
                role = "system"
            content = turn.get("content")
            if role not in ("system", "user", "assistant") or not isinstance(content, str) or turn.get("tool_calls"):
                raise ValueError("Only system, user and assistant text turns are supported")
            scaffold(f"<|im_start|>{role}\n")
            if role == "assistant":
                reason = turn.get("reasoning_content", turn.get("reasoning")) or ""
                if not isinstance(reason, str):
                    raise ValueError("Invalid assistant reasoning content")
                scaffold("<think>")
                ids.extend(self.encode_text(reason.strip()))
                scaffold("</think>")
                content = content.strip()
            ids.extend(self.encode_text(content))
            scaffold("<|im_end|>\n")
        scaffold("<|im_start|>assistant\n<think>")
        if reasoning == "off":
            scaffold("</think>")
        return ids


def declared_text_context(model_config: dict) -> int:
    """Use the text model's position limit, never the vision encoder's."""
    text_config = model_config.get("text_config")
    limit = text_config.get("max_position_embeddings") if isinstance(text_config, dict) else None
    if type(limit) is not int or limit < 2:
        raise ValueError("Invalid Qwen4 text context limit")
    return limit


class Qwen4TextModel:
    """One model, owned and used on one inference thread at a time."""

    def __init__(self, path: Path, *, mtp: bool = False, config: RuntimeConfig | None = None,
                 cache_dir: Path | None = None, cache_namespace: str = ""):
        from ..patches.mlx_vlm_qwen4_exp_compat import configure_qwen4_exp_runtime
        from mlx_vlm.utils import load_model

        model_config = json.loads((path / "config.json").read_text(encoding="utf-8"))
        if model_config.get("model_type") != "qwen4_moe" or model_config.get("model_file"):
            raise ValueError("Unsupported Qwen4 model configuration")
        self.context_limit = declared_text_context(model_config)
        self.tokenizer = Qwen4Tokenizer(path)
        config = config or RuntimeConfig()
        resident = config.cache_ngram_in_ram and supports_ngram_ram()
        self.ple_mode = configure_qwen4_exp_runtime(path, "resident" if resident else "mmap", mtp_enabled=mtp)
        self.model = load_model(path, strict=True, trust_remote_code=False)
        self.draft_calls = 0
        self._batched_model = None
        self.prompt_cache = None
        if cache_namespace and not mtp and (config.cache_hot_cache_enabled or config.cache_ssd_cache_enabled):
            self.prompt_cache = PromptCache(
                self.model.language_model.make_cache, cache_namespace + ":" + self.ple_mode,
                hot_bytes=(config.cache_hot_cache_mib << 20) if config.cache_hot_cache_enabled else 0,
                hot_entries=config.cache_max_hot_entries,
                directory=cache_dir,
                disk_bytes=(config.cache_ssd_cache_gib << 30) if config.cache_ssd_cache_enabled else 0,
                disk_entries=config.cache_max_ssd_entries,
            )
        if mtp:
            from ..models.vlm import VLMModelAdapter
            from ..patches.mlx_lm_mtp import batch_generator
            from mlx_vlm.models.qwen4_exp.language import get_mtp_runtime

            if not get_mtp_runtime().enabled or not batch_generator.apply():
                raise RuntimeError("Qwen4 MTP runtime unavailable")
            owner = ref(self)

            class CountedAdapter(VLMModelAdapter):
                def mtp_forward(self, *args, **kwargs):
                    current = owner()
                    if current is not None:
                        current.draft_calls += 1
                    return super().mtp_forward(*args, **kwargs)

            adapted = CountedAdapter(self.model)
            if adapted.mtp is None:
                raise RuntimeError("Qwen4 MTP head unavailable")
            self._batched_model = adapted

    @property
    def mtp_enabled(self) -> bool:
        return self._batched_model is not None

    def _tokens(self, ids: list[int], max_tokens: int, temperature: float, *,
                top_p: float, top_k: int, repetition_penalty: float, prefill_step_size: int) -> Iterator[int]:
        from mlx_lm.sample_utils import make_sampler, make_logits_processors

        sampler = make_sampler(temp=temperature, top_p=top_p, top_k=top_k)
        processors = make_logits_processors(repetition_penalty=repetition_penalty or None)
        if self._batched_model is not None:
            from mlx_lm.generate import BatchGenerator

            batch = BatchGenerator(
                self._batched_model, max_tokens=max_tokens,
                stop_tokens=[[token] for token in sorted(_STOP_IDS)],
                sampler=sampler, logits_processors=processors, completion_batch_size=1, prefill_batch_size=1,
                prefill_step_size=prefill_step_size,
            )
            try:
                batch.insert([ids])
                while True:
                    progress, steps = batch.next()
                    if not progress and not steps:
                        raise RuntimeError("Qwen4 batch ended without a finish reason")
                    for step in steps:
                        yield int(step.token)
                        if step.finish_reason:
                            return
            finally:
                batch.close()
        else:
            import mlx.core as mx
            from mlx_vlm.generate import generate_step

            opts = {}
            cached = 0
            cache = self.prompt_cache
            lm = self.model.language_model
            if cache is not None:
                cached, state = cache.lookup(ids, prefill_step_size)
                opts["prompt_cache"] = state
                if cached:
                    position_ids, rope_deltas = lm.get_rope_index(mx.array([ids]), attention_mask=None)
                    opts.update(position_ids=position_ids, rope_deltas=rope_deltas)
                    # The backend only sees the uncached suffix. Keep the same
                    # repetition history as a cold request (last 20 tokens).
                    prefix = mx.array(ids[max(0, cached - 20):cached])
                    processors = [lambda tokens, logits, p=p: p(mx.concatenate((prefix, tokens)), logits)
                                  for p in processors]
                boundary = cache.longest_boundary(ids)
                if boundary > cached:
                    opts["prompt_cache_checkpoint_len"] = boundary - cached
                    opts["prompt_cache_checkpoint"] = lambda n, c: cache.store(ids, prefill_step_size, cached + n, c)
            tokens = generate_step(mx.array([ids[cached:]]), self.model, pixel_values=None, mask=None,
                                   max_tokens=max_tokens, sampler=sampler, logits_processors=processors,
                                   prefill_step_size=prefill_step_size, **opts)
            # qwen3_5's language wrapper stores RoPE metadata on the model.
            # The text iterators share one owner thread, so scope that metadata
            # to each step before yielding control to another request.
            state = (None, None)
            try:
                while True:
                    previous = lm._position_ids, lm._rope_deltas
                    lm._position_ids, lm._rope_deltas = state
                    try:
                        token, _ = next(tokens)
                    except StopIteration:
                        return
                    finally:
                        state = lm._position_ids, lm._rope_deltas
                        lm._position_ids, lm._rope_deltas = previous
                    yield int(token)
            finally:
                tokens.close()

    def generate(
        self, ids: list[int], *, max_tokens: int, temperature: float,
        top_p: float = 0.95, top_k: int = 50, repetition_penalty: float = 1.1,
        prefill_step_size: int = 2048, on_token: Callable[[], None] | None = None,
    ) -> Iterator[str]:
        decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
        tokens = self._tokens(ids, max_tokens, temperature, top_p=top_p, top_k=top_k,
                              repetition_penalty=repetition_penalty, prefill_step_size=prefill_step_size)
        try:
            for token_id in tokens:
                if token_id in _STOP_IDS:
                    break
                if on_token is not None:
                    on_token()
                part = decoder.decode(self.tokenizer.encoding.decode_single_token_bytes(token_id))
                yield part
        finally:
            tokens.close()
        tail = decoder.decode(b"", final=True)
        if tail:
            yield tail
