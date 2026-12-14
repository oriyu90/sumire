"""Chat Completions function-tool validation and bounded Qwen4 output filtering.

There is no tool registry, dispatch or execution: tools are request-local data.
"""
from __future__ import annotations

import json
import re
import uuid
from collections.abc import Callable, Iterator
from dataclasses import dataclass


_NAME = re.compile(r"[A-Za-z0-9_-]{1,64}\Z")
_KEY = re.compile(r"[^<>\r\n\x00]{1,256}\Z")
_MAX_TOOLS = 128
_MAX_CALLS = 32
_MAX_BODY = 64 * 1024  # characters retained per generated call
_OPEN = "<tool_call>"
_CLOSE = "</tool_call>"
_DISCARD = {
    "<function=": "</function>", "<parameter=": "</parameter>",
    "<tool_response>": "</tool_response>", "<think>": "</think>", "<tools>": "</tools>",
}
_MARKERS = (_OPEN, _CLOSE, *_DISCARD, *_DISCARD.values(), "<|im_start|>", "<|im_end|>", "<|endoftext|>")
_MARKER = re.compile("|".join(map(re.escape, _MARKERS)))
_PREFIXES = {s[:i] for s in _MARKERS for i in range(1, len(s))}
_MAX_MARKER = max(map(len, _MARKERS))
_BODY_MARKER = re.compile(f"{re.escape(_OPEN)}|{re.escape(_CLOSE)}")
_FUNCTION = re.compile(r"\s*<function=([A-Za-z0-9_-]{1,64})>\r?\n(.*)</function>\s*\Z", re.DOTALL)
_PARAMETER = re.compile(r"[ \t\r\n]*<parameter=([^<>\r\n\x00]{1,256})>\r?\n")
_PARAMETER_END = re.compile(r"\r?\n</parameter>[ \t]*(?:\r?\n|\Z)")


def _json(value) -> str:
    return json.dumps(value, ensure_ascii=False, allow_nan=False)


def _load_json(value: str):
    def reject_constant(_):
        raise ValueError("Invalid JSON constant")

    def unique_object(items):
        result = dict(items)
        if len(result) != len(items):
            raise ValueError("Duplicate JSON key")
        return result

    return json.loads(value, parse_constant=reject_constant, object_pairs_hook=unique_object)


def _is_name(value) -> bool:
    return isinstance(value, str) and bool(_NAME.fullmatch(value))


def _is_key(value) -> bool:
    return isinstance(value, str) and bool(_KEY.fullmatch(value))


@dataclass(frozen=True)
class ChatPrompt:
    # A content normalizer may preserve ordered content parts here; text-only
    # callers use a str. History calls carry decoded JSON argument objects.
    messages: tuple[dict, ...]
    tools: tuple[dict, ...] = ()
    choice: str = "none"
    parallel: bool = True
    named_tool: str | None = None

    @property
    def active_tools(self) -> tuple[dict, ...]:
        if self.choice == "none":
            return ()
        if self.named_tool is not None:
            return tuple(t for t in self.tools if t["function"]["name"] == self.named_tool)
        return self.tools


def _tool_options(body: dict):
    raw = body.get("tools", [])
    if not isinstance(raw, list) or len(raw) > _MAX_TOOLS:
        raise ValueError("Expected a bounded list of function tools")
    tools = {}
    for tool in raw:
        fn = tool.get("function") if isinstance(tool, dict) and tool.get("type") == "function" else None
        if not isinstance(fn, dict) or not _is_name(fn.get("name")) or fn["name"] in tools:
            raise ValueError("Expected unique function tool names of 1 to 64 letters, digits, underscores or hyphens")
        if "description" in fn and not isinstance(fn["description"], str):
            raise ValueError("Tool description must be text")
        if fn.get("strict") is not None and fn["strict"] is not False:
            raise ValueError("Strict tool schemas are not supported")
        if "parameters" in fn:
            schema = fn["parameters"]
            if not isinstance(schema, dict) or schema.get("type", "object") != "object":
                raise ValueError("Tool parameters must be a JSON schema for an object")
            props = schema.get("properties", {})
            if not isinstance(props, dict) or any(not _is_key(k) or not isinstance(v, (dict, bool))
                                                  for k, v in props.items()):
                raise ValueError("Invalid tool parameter properties")
            required = schema.get("required", [])
            if not isinstance(required, list) or any(not _is_key(k) for k in required):
                raise ValueError("Invalid required tool parameters")
            try:
                _json(schema)
            except (ValueError, RecursionError):
                raise ValueError("Invalid tool parameter schema") from None
        tools[fn["name"]] = {"type": "function", "function": {k: fn[k] for k in
                              ("name", "description", "parameters", "strict") if k in fn}}

    if any(k in body for k in ("functions", "function_call")):
        raise ValueError("Use tools and tool_choice instead of legacy functions or function_call")
    choice = body.get("tool_choice")
    name = None
    if choice is None:
        choice = "auto" if tools else "none"
    elif isinstance(choice, dict):
        fn = choice.get("function") if choice.get("type") == "function" else None
        name = fn.get("name") if isinstance(fn, dict) else None
        if not _is_name(name) or name not in tools:
            raise ValueError("Named tool choice must match a declared function")
        choice = "required"
    elif choice not in ("auto", "required", "none"):
        raise ValueError("Invalid tool_choice")
    if not tools and choice != "none":
        raise ValueError("tool_choice requires function tools")
    parallel = body.get("parallel_tool_calls", True)
    if type(parallel) is not bool:
        raise ValueError("parallel_tool_calls must be a boolean")
    return tuple(tools.values()), choice, parallel, name


def _call_id(value):
    if not isinstance(value, str) or not value.strip() or len(value) > 256:
        raise ValueError("Expected a nonempty tool call ID")
    return value


def _history_calls(raw, seen: set) -> list[dict]:
    if not isinstance(raw, list) or len(raw) > _MAX_CALLS:
        raise ValueError("Expected a bounded list of assistant tool calls")
    calls = []
    for item in raw:
        fn = item.get("function") if isinstance(item, dict) and item.get("type") == "function" else None
        if not isinstance(fn, dict) or not _is_name(fn.get("name")):
            raise ValueError("Invalid assistant function tool call")
        call_id = _call_id(item.get("id"))
        if call_id in seen:
            raise ValueError("Duplicate assistant tool call ID")
        seen.add(call_id)
        raw_args = fn.get("arguments")
        if not isinstance(raw_args, str) or len(raw_args) > _MAX_BODY:
            raise ValueError("Tool call arguments must be a JSON object string")
        try:
            args = _load_json(raw_args)
            _json(args)  # Reject numbers overflowing finite JSON representation.
        except (ValueError, RecursionError):
            raise ValueError("Invalid tool call arguments JSON") from None
        if not isinstance(args, dict) or any(not _is_key(k) for k in args):
            raise ValueError("Invalid tool call arguments object")
        calls.append({"id": call_id, "type": "function", "function": {"name": fn["name"], "arguments": args}})
    return calls


def normalize_chat(body: dict, *, parse_content: Callable, parse_user_content: Callable | None = None) -> ChatPrompt:
    tools, choice, parallel, name = _tool_options(body)
    raw = body.get("messages")
    if not isinstance(raw, list) or not raw:
        raise ValueError("Expected a nonempty message list")
    messages = []
    pending: dict[str, dict | None] = {}
    remaining = 0
    seen: set[str] = set()
    for item in raw:
        if not isinstance(item, dict) or item.get("type", "message") != "message":
            raise ValueError("Invalid Chat Completions message")
        role = item.get("role")
        if role not in ("system", "developer", "user", "assistant", "tool") or "function_call" in item:
            raise ValueError("Invalid Chat Completions message role or legacy function_call")
        if role == "tool":
            call_id = _call_id(item.get("tool_call_id"))
            if call_id not in pending or pending[call_id] is not None or item.get("tool_calls") is not None:
                raise ValueError("Tool result does not match an unresolved assistant call")
            pending[call_id] = {"role": role, "content": parse_content(item.get("content")), "tool_call_id": call_id}
            remaining -= 1
            if not remaining:
                messages.extend(pending.values())  # Qwen4 associates results by call order, not ID tokens.
                pending.clear()
            continue
        if remaining:
            raise ValueError("Assistant tool calls require all results before the next message")
        if "tool_call_id" in item:
            raise ValueError("Only tool messages may carry a tool_call_id")
        calls = []
        if item.get("tool_calls") is not None:
            if role != "assistant":
                raise ValueError("Only assistant messages may contain tool_calls")
            calls = _history_calls(item["tool_calls"], seen)
        content = item.get("content")
        parser = parse_user_content if role == "user" and parse_user_content is not None else parse_content
        turn = {"role": role, "content": "" if content is None and calls else parser(content)}
        if calls:
            turn["tool_calls"] = calls
            pending.update((call["id"], None) for call in calls)
            remaining = len(calls)
        messages.append(turn)
    if remaining:
        raise ValueError("Assistant tool calls require all tool results")
    return ChatPrompt(tuple(messages), tools, choice, parallel, name)


def _typed_value(raw: str, schema):
    kind = schema.get("type") if isinstance(schema, dict) else None
    if kind == "string":
        return raw
    if not isinstance(kind, (str, list)):
        # Match the checkpoint convention for ambiguous types without changing
        # ordinary numeric-looking strings unless the schema asks for it.
        try:
            value = _load_json(raw)
        except ValueError:
            return raw
        return value if isinstance(value, (dict, list)) else raw
    kinds = kind if isinstance(kind, list) else [kind]
    try:
        value = _load_json(raw)
    except ValueError:
        if "string" in kinds:
            return raw
        raise
    actual = {type(None): "null", bool: "boolean", int: "integer", float: "number", str: "string",
              list: "array", dict: "object"}[type(value)]
    if actual in kinds or (actual == "integer" and "number" in kinds):
        return value
    if "string" in kinds:
        return raw
    if not any(k in ("null", "boolean", "integer", "number", "string", "array", "object") for k in kinds):
        return raw
    raise ValueError("Wrong tool argument type")


def _parse_call(body: str, tools: dict) -> tuple[str, str] | None:
    match = _FUNCTION.fullmatch(body)
    if not match or match[1] not in tools:
        return None
    name, parameters = match.groups()
    schema = tools[name].get("parameters", {})
    properties = schema.get("properties", {})
    args = {}
    offset = 0
    while offset < len(parameters):
        param = _PARAMETER.match(parameters, offset)
        if param is None:
            if parameters[offset:].strip():
                return None
            break
        end = _PARAMETER_END.search(parameters, param.end())
        key = param[1]
        if end is None or key in args or (key not in properties and schema.get("additionalProperties") is False):
            return None
        raw = parameters[param.end():end.start()]
        # An unclosed argument must not swallow a later argument's delimiter.
        if re.search(r"(?:^|\r?\n)<parameter=", raw):
            return None
        args[key] = _typed_value(raw, properties.get(key, schema.get("additionalProperties")))
        offset = end.end()
    if any(k not in args for k in schema.get("required", ())):
        return None
    return name, _json(args)


@dataclass(frozen=True)
class ToolCall:
    index: int
    id: str
    name: str
    arguments: str

    def wire(self) -> dict:
        return {"id": self.id, "type": "function", "function": {"name": self.name, "arguments": self.arguments}}


def _split_prefix(text: str, prefixes: set[str]) -> tuple[str, str]:
    # All markers start with <; only a short trailing fragment is ambiguous.
    pos = text.rfind("<", max(0, len(text) - _MAX_MARKER))
    if pos >= 0 and text[pos:] in prefixes:
        return text[:pos], text[pos:]
    return text, ""


class ChatOutput:
    """Incrementally emit safe text or complete calls; never emit a partial call.

    Buffer only a marker prefix and at most one bounded call body. After an
    overflow, drop that block through its close marker and continue scanning.
    """
    def __init__(self, prompt: ChatPrompt):
        self.tools = {t["function"]["name"]: t["function"] for t in prompt.active_tools}
        self.limit = _MAX_CALLS if prompt.parallel and prompt.named_tool is None else 1
        self.required = prompt.choice == "required"
        self.count = 0
        self.pending = ""
        self.close = None
        self.body: list[str] | None = None
        self.size = 0
        self.depth = 0

    def _buffer(self, body: str):
        if self.body is not None and body:
            self.size += len(body)
            if self.size > _MAX_BODY:
                self.body = None
            else:
                self.body.append(body)

    def feed(self, text: str) -> Iterator[str | ToolCall]:
        text = self.pending + text
        self.pending = ""
        offset = 0
        while offset < len(text):
            if self.close is None:
                marker = _MARKER.search(text, offset)
                if marker is None:
                    plain, self.pending = _split_prefix(text[offset:], _PREFIXES)
                    if plain:
                        yield plain
                    return
                plain = text[offset:marker.start()]
                if plain:
                    yield plain
                tag = marker[0]
                if tag == _OPEN:
                    self.close = _CLOSE
                    self.body = [] if self.tools and self.count < self.limit else None
                    self.size = 0
                    self.depth = 1
                elif tag in _DISCARD:
                    self.close = _DISCARD[tag]
                offset = marker.end()
                continue

            if self.close == _CLOSE:
                marker = _BODY_MARKER.search(text, offset)
                if marker is None:
                    piece, self.pending = _split_prefix(text[offset:], _PREFIXES)
                    self._buffer(piece)
                    return
                if marker[0] == _OPEN:
                    self.body = None  # Do not accept a nested/malformed call.
                    self.depth += 1
                    offset = marker.end()
                    continue
                self._buffer(text[offset:marker.start()])
                offset = marker.end()
                self.depth -= 1
                if self.depth:
                    continue
                body, self.body = self.body, None
                self.close = None
                if body is not None:
                    try:
                        parsed = _parse_call("".join(body), self.tools)
                    except (ValueError, RecursionError):
                        parsed = None
                    if parsed is not None:
                        call = ToolCall(self.count, "call_" + uuid.uuid4().hex, *parsed)
                        self.count += 1
                        yield call
                continue

            at = text.find(self.close, offset)
            if at < 0:
                _, self.pending = _split_prefix(text[offset:], _PREFIXES)
                return
            offset = at + len(self.close)
            self.close = None

    def finish_reason(self, reason: str) -> str:
        if self.count:
            return "tool_calls"
        if self.required and reason != "length":
            raise RuntimeError("Model did not produce a valid required tool call")
        return reason
