"""Wire adapters for the four stateless inference endpoints."""
from __future__ import annotations

import json
import time
import uuid

from .chat_tools import ChatOutput, ChatPrompt, ToolCall, normalize_chat
from .engine import TextEnd


def _text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list) and all(
        isinstance(part, dict) and part.get("type") in ("text", "input_text", "output_text")
        and isinstance(part.get("text"), str) for part in content
    ):
        return "".join(part["text"] for part in content)
    raise ValueError("Only text input is supported")


def _messages(value):
    if not isinstance(value, list) or not value:
        raise ValueError("Expected a nonempty message list")
    result = []
    for item in value:
        if (not isinstance(item, dict) or item.get("type", "message") != "message"
                or item.get("role") not in ("system", "developer", "assistant", "user")
                or item.get("tool_calls")):
            raise ValueError("Only system, developer, user and assistant text messages are supported")
        result.append({"role": item["role"], "content": _text(item.get("content"))})
    return result


def prompt_for(kind: str, body: dict, *, parse_chat_content=None):
    if kind != "chat" and (body.get("tools") or body.get("tool_choice") not in (None, "none")
                           or any(k in body for k in ("functions", "function_call"))):
        raise ValueError("Tool calls are not supported")
    if body.get("n", 1) != 1:
        raise ValueError("Only one output per request is supported")
    if body.get("stop") or body.get("stop_sequences"):
        raise ValueError("Custom stop sequences are not supported in this alpha")
    if kind == "chat":
        return normalize_chat(body, parse_content=_text, parse_user_content=parse_chat_content)
    if kind == "responses" and (body.get("store") not in (None, False) or
                                body.get("previous_response_id") is not None or body.get("conversation") is not None):
        raise ValueError("RESPONSES_STATELESS_ONLY")
    if kind == "completions":
        prompt = body.get("prompt")
        if not isinstance(prompt, str) or not prompt:
            raise ValueError("Expected one nonempty text prompt")
        if body.get("suffix") or body.get("echo") or body.get("logprobs"):
            raise ValueError("Suffix, echo and logprobs are not supported")
        return prompt
    if kind == "responses":
        value = body.get("input")
        messages = [{"role": "user", "content": value}] if isinstance(value, str) else _messages(value)
        system = body.get("instructions")
    else:
        messages = _messages(body.get("messages"))
        system = body.get("system") if kind == "messages" else None
    if system is not None:
        messages.insert(0, {"role": "system", "content": _text(system)})
    return messages


class TextWire:
    def __init__(self, kind: str, model: str, input_tokens: int, *, chat_prompt: ChatPrompt | None = None):
        self.kind = kind
        self.model = model
        self.input_tokens = input_tokens
        prefix = {"chat": "chatcmpl-", "completions": "cmpl-", "messages": "msg_", "responses": "resp_"}[kind]
        self.id = prefix + uuid.uuid4().hex
        self.item_id = "msg_" + uuid.uuid4().hex
        self.created = int(time.time())
        self.sequence = 0
        self.chat_output = ChatOutput(chat_prompt) if chat_prompt is not None else None

    def consume(self, text):
        if self.chat_output is None:
            yield text
        else:
            yield from self.chat_output.feed(text)

    def _reason(self, end):
        return self.chat_output.finish_reason(end.reason) if self.chat_output is not None else end.reason

    def _openai(self, kind):
        return {"id": self.id, "object": kind, "created": self.created, "model": self.model}

    def _openai_usage(self, end):
        return {"prompt_tokens": self.input_tokens, "completion_tokens": end.output_tokens,
                "total_tokens": self.input_tokens + end.output_tokens}

    def _message(self, content, end=None):
        return {"id": self.id, "type": "message", "role": "assistant", "model": self.model,
                "content": content, "stop_sequence": None,
                "stop_reason": self._anthropic_stop(end) if end else None,
                "usage": {"input_tokens": self.input_tokens, "output_tokens": end.output_tokens if end else 0}}

    @staticmethod
    def _anthropic_stop(end):
        return "max_tokens" if end.reason == "length" else "end_turn"

    @staticmethod
    def _output_text(text):
        return {"type": "output_text", "text": text, "annotations": []}

    def _output_item(self, status, content):
        return {"id": self.item_id, "type": "message", "role": "assistant", "status": status, "content": content}

    def _response(self, output, end=None):
        return {"id": self.id, "object": "response", "created_at": self.created, "model": self.model,
                "status": "in_progress" if end is None else "incomplete" if end.reason == "length" else "completed",
                "output": output, "error": None, "store": False,
                "incomplete_details": {"reason": "max_output_tokens"} if end and end.reason == "length" else None,
                "usage": None if end is None else {"input_tokens": self.input_tokens,
                    "output_tokens": end.output_tokens, "total_tokens": self.input_tokens + end.output_tokens}}

    def json_result(self, text: str, end: TextEnd, tool_calls: list[ToolCall]) -> dict:
        if self.kind == "messages":
            return self._message([{"type": "text", "text": text}], end)
        if self.kind == "responses":
            status = "incomplete" if end.reason == "length" else "completed"
            return self._response([self._output_item(status, [self._output_text(text)])], end)
        if self.kind == "chat":
            data = self._openai("chat.completion")
            message = {"role": "assistant", "content": text if text or not tool_calls else None}
            if tool_calls:
                message["tool_calls"] = [call.wire() for call in tool_calls]
            choice = {"message": message}
        else:
            data = self._openai("text_completion")
            choice = {"text": text, "logprobs": None}
        data.update(choices=[{"index": 0, "finish_reason": self._reason(end), **choice}], usage=self._openai_usage(end))
        return data

    @staticmethod
    def _sse(data, event=None):
        prefix = f"event: {event}\n" if event else ""
        return f"{prefix}data: {json.dumps(data, ensure_ascii=False)}\n\n"

    def _named(self, kind, **data):
        if self.kind == "responses":
            data["sequence_number"] = self.sequence
            self.sequence += 1
        return self._sse({"type": kind, **data}, kind)

    def _chunk(self, text=None, reason=None, initial=False, tool_call=None):
        if self.kind == "chat":
            payload = self._openai("chat.completion.chunk")
            if tool_call is not None:
                delta = {"tool_calls": [{"index": tool_call.index, **tool_call.wire()}]}
            elif initial:
                delta = {"role": "assistant", "content": ""}
            else:
                delta = {} if text is None else {"content": text}
            choice = {"delta": delta}
        else:
            payload = self._openai("text_completion")
            choice = {"text": text or "", "logprobs": None}
        payload["choices"] = [{"index": 0, "finish_reason": reason, **choice}]
        return self._sse(payload)

    def start(self):
        if self.kind == "chat":
            yield self._chunk(initial=True)
        elif self.kind == "messages":
            yield self._named("message_start", message=self._message([]))
            yield self._named("content_block_start", index=0, content_block={"type": "text", "text": ""})
        elif self.kind == "responses":
            yield self._named("response.created", response=self._response([]))
            yield self._named("response.in_progress", response=self._response([]))
            yield self._named("response.output_item.added", output_index=0, item=self._output_item("in_progress", []))
            yield self._named("response.content_part.added", item_id=self.item_id, output_index=0, content_index=0,
                              part=self._output_text(""))

    def delta(self, text):
        if isinstance(text, ToolCall):
            return self._chunk(tool_call=text)
        if self.kind == "messages":
            return self._named("content_block_delta", index=0, delta={"type": "text_delta", "text": text})
        if self.kind == "responses":
            return self._named("response.output_text.delta", item_id=self.item_id, output_index=0, content_index=0,
                               delta=text, logprobs=[])
        return self._chunk(text=text)

    def finish(self, text, end, include_usage=False):
        if self.kind == "messages":
            yield self._named("content_block_stop", index=0)
            yield self._named("message_delta", delta={"stop_reason": self._anthropic_stop(end), "stop_sequence": None},
                              usage={"output_tokens": end.output_tokens})
            yield self._named("message_stop")
        elif self.kind == "responses":
            status = "incomplete" if end.reason == "length" else "completed"
            part = self._output_text(text)
            item = self._output_item(status, [part])
            location = {"item_id": self.item_id, "output_index": 0, "content_index": 0}
            yield self._named("response.output_text.done", text=text, logprobs=[], **location)
            yield self._named("response.content_part.done", part=part, **location)
            yield self._named("response.output_item.done", output_index=0, item=item)
            yield self._named(f"response.{status}", response=self._response([item], end))
        else:
            yield self._chunk(reason=self._reason(end))
            if include_usage:
                kind = "chat.completion.chunk" if self.kind == "chat" else "text_completion"
                yield self._sse({**self._openai(kind), "choices": [], "usage": self._openai_usage(end)})
            yield "data: [DONE]\n\n"

    def failed(self):
        error = {"type": "server_error", "message": "Generation interrupted"}
        if self.kind == "responses":
            return self._named("error", code="server_error", message=error["message"], param=None)
        if self.kind == "messages":
            return self._named("error", error=error)
        return self._sse({"error": error})
