import json
import os
import unittest
from hashlib import sha256
from unittest.mock import patch

from fastapi.testclient import TestClient

from sumire.runtime.chat_tools import ChatOutput, ToolCall, _MAX_BODY
from sumire.runtime.config_adapter import RuntimeConfig
from sumire.runtime.engine import TextEnd, TextStart
from sumire.runtime.qwen4_text import Qwen4Tokenizer, _CONTROLS
from sumire.runtime.server import create_app
from sumire.runtime.text_api import prompt_for


ADD = {"type": "function", "function": {"name": "add_numbers", "description": "Add two integers",
       "parameters": {"type": "object", "properties": {"a": {"type": "integer"}, "b": {"type": "integer"}},
                      "required": ["a", "b"], "additionalProperties": False}}}
OTHER = {"type": "function", "function": {"name": "other"}}
USER = {"role": "user", "content": "What is 2 plus 3?"}
BODY = {"messages": [USER], "tools": [ADD]}
ROUTE = "/v1/chat/completions"


def markup(name="add_numbers", args=(("a", 2), ("b", 3))):
    body = "".join(f"<parameter={key}>\n{value}\n</parameter>\n" for key, value in args)
    return f"<tool_call>\n<function={name}>\n{body}</function>\n</tool_call>"


def past_call(call_id, *, args='{"a":2,"b":3}'):
    return {"id": call_id, "type": "function", "function": {"name": "add_numbers", "arguments": args}}


def sse(reply):
    return [line[6:] for line in reply.text.splitlines() if line.startswith("data: ")]


class FakeEngine:
    max_active_requests = 1
    runtime_config = RuntimeConfig()

    def __init__(self):
        self.prompts = []
        self.closed = 0
        self.output = markup()
        self.reason = "stop"

    def get_status(self):
        return {"loaded": True, "variant": "oq4e"}

    def touch_activity(self):
        pass

    async def stream_text(self, variant, prompt, max_tokens, temperature, **options):
        self.prompts.append(prompt)
        try:
            yield TextStart(70)
            for char in self.output:
                yield char
            yield TextEnd(len(self.output), self.reason)
        finally:
            self.closed += 1


class TestChatToolWire(unittest.TestCase):
    def setUp(self):
        self.engine = FakeEngine()
        key = "arithmetic-fixture-key"
        with patch.dict(os.environ, {"SUMIRE_API_KEY_SHA256": sha256(key.encode()).hexdigest(),
                                     "SUMIRE_DEV_STUB_ENGINE": "0"}):
            app = create_app(self.engine.runtime_config, None, self.engine)
        self.client = self.enterContext(TestClient(app, headers={"Authorization": f"Bearer {key}"}))

    def test_json_fixture_roundtrip_correlates_client_supplied_result(self):
        first = self.client.post(ROUTE, json=BODY)
        self.assertEqual(first.status_code, 200)
        data = first.json()
        choice = data["choices"][0]
        self.assertEqual(choice["finish_reason"], "tool_calls")
        self.assertEqual(data["usage"]["completion_tokens"], len(self.engine.output))
        message = choice["message"]
        self.assertIsNone(message["content"])
        call, = message["tool_calls"]
        self.assertTrue(call["id"].startswith("call_"))
        self.assertEqual(call["type"], "function")
        self.assertEqual(call["function"]["name"], "add_numbers")
        self.assertEqual(json.loads(call["function"]["arguments"]), {"a": 2, "b": 3})
        self.assertNotIn("<tool_call>", first.text)

        # Literal fixture result supplied by the client, never computed by a tool runner.
        self.engine.output = "The sum is 5."
        followup = [USER, message, {"role": "tool", "tool_call_id": call["id"], "content": "5"}]
        second = self.client.post(ROUTE, json={**BODY, "messages": followup})
        self.assertEqual(second.status_code, 200)
        self.assertEqual(second.json()["choices"][0], {"index": 0, "finish_reason": "stop",
                         "message": {"role": "assistant", "content": "The sum is 5."}})
        prompt = self.engine.prompts[-1]
        self.assertEqual(prompt.messages[-2]["tool_calls"][0]["function"]["arguments"], {"a": 2, "b": 3})
        self.assertEqual(prompt.messages[-1], followup[-1])
        self.assertEqual(self.engine.closed, 2)

    def test_sse_deltas_ids_order_finish_and_usage(self):
        self.engine.output = "Let me check. " + markup() + "\n" + markup(args=(("a", 7), ("b", 8)))
        reply = self.client.post(ROUTE, json={**BODY, "stream": True, "stream_options": {"include_usage": True}})
        self.assertEqual(reply.status_code, 200)
        self.assertNotIn("<tool_call>", reply.text)
        frames = sse(reply)
        self.assertEqual(frames.pop(), "[DONE]")
        payloads = [json.loads(frame) for frame in frames]
        self.assertEqual(len({payload["id"] for payload in payloads}), 1)
        self.assertEqual(payloads[0]["choices"][0]["delta"]["role"], "assistant")
        self.assertEqual(payloads[-1]["choices"], [])
        self.assertEqual(payloads[-1]["usage"]["total_tokens"], 70 + len(self.engine.output))
        choices = [payload["choices"][0] for payload in payloads[:-1]]
        self.assertEqual(choices[-1]["finish_reason"], "tool_calls")
        deltas = [choice["delta"] for choice in choices]
        calls = [call for delta in deltas for call in delta.get("tool_calls", [])]
        self.assertEqual([c["index"] for c in calls], [0, 1])
        self.assertEqual(len({c["id"] for c in calls}), 2)
        self.assertEqual([json.loads(c["function"]["arguments"]) for c in calls], [{"a": 2, "b": 3}, {"a": 7, "b": 8}])
        self.assertEqual("".join(d.get("content", "") for d in deltas), "Let me check. \n")
        self.assertEqual(self.engine.closed, 1)

    def test_choice_none_parallel_limit_and_named_choice(self):
        self.engine.output = markup("other", ()) + markup() + markup()
        cases = [({"tool_choice": "none"}, []), ({"parallel_tool_calls": False}, ["other"]),
                 ({"tool_choice": {"type": "function", "function": {"name": "add_numbers"}}}, ["add_numbers"]),
                 ({"tool_choice": "required"}, ["other", "add_numbers", "add_numbers"])]
        for options, expected in cases:
            with self.subTest(options=options):
                reply = self.client.post(ROUTE, json={**BODY, "tools": [ADD, OTHER], **options})
                self.assertEqual(reply.status_code, 200)
                self.assertNotIn("<function=", reply.text)
                choice = reply.json()["choices"][0]
                self.assertEqual(choice["finish_reason"], "tool_calls" if expected else "stop")
                self.assertEqual([c["function"]["name"] for c in choice["message"].get("tool_calls", [])], expected)
        self.assertEqual(self.engine.prompts[0].active_tools, ())
        self.assertEqual(self.engine.prompts[2].active_tools, (ADD,))

    def test_required_failure_and_length_do_not_invent_a_call(self):
        self.engine.output = "<tool_call>\n<function=undeclared>\n</function>\n</tool_call>"
        body = {**BODY, "tool_choice": "required"}
        self.assertEqual(self.client.post(ROUTE, json=body).status_code, 500)
        stream = self.client.post(ROUTE, json={**body, "stream": True})
        frames = [json.loads(frame) for frame in sse(stream)]
        self.assertEqual(frames[-1]["error"]["type"], "server_error")
        self.assertNotIn("undeclared", stream.text)
        self.engine.output = markup()[:-5]
        self.engine.reason = "length"
        result = self.client.post(ROUTE, json=body).json()["choices"][0]
        self.assertEqual(result["finish_reason"], "length")
        self.assertEqual(result["message"]["content"], "")
        self.assertNotIn("tool_calls", result["message"])

    def test_invalid_inputs_rejected_before_generation(self):
        a = {"role": "assistant", "content": None, "tool_calls": [past_call("a")]}
        r = {"role": "tool", "content": "5", "tool_call_id": "a"}
        for options in ({"tools": {}}, {"tools": [{"type": "web_search"}]}, {"tools": [ADD, ADD]},
                        {"tools": [{"type": "function", "function": {"name": "x>"}}]},
                        {"tools": [{"type": "function", "function": {"name": "x", "parameters": []}}]},
                        {"tool_choice": "bogus"}, {"tools": [], "tool_choice": "required"},
                        {"tool_choice": {"type": "function", "function": {"name": "undeclared"}}},
                        {"parallel_tool_calls": 1}, {"functions": []}, {"messages": [USER, r]},
                        {"messages": [USER, a]}, {"messages": [USER, a, USER, r]},
                        {"messages": [USER, a, {**r, "tool_call_id": "b"}]}, {"messages": [USER, a, r, r]},
                        {"messages": [USER, {**a, "tool_calls": [past_call("a"), past_call("a")]}, r]},
                        {"messages": [USER, {**a, "tool_calls": [past_call("a", args="[1]")]}, r]},
                        {"messages": [USER, {**a, "tool_calls": [past_call("a", args='{"a":1,"a":2}')]}, r]}):
            with self.subTest(options=options):
                self.assertEqual(self.client.post(ROUTE, json={**BODY, **options}).status_code, 400)
        for endpoint, payload in (("completions", {"prompt": "x"}), ("responses", {"input": "x"}),
                                  ("messages", {"messages": [USER]})):
            self.assertEqual(self.client.post(f"/v1/{endpoint}", json={**payload, "tools": [ADD]}).status_code, 400)
        self.assertEqual(self.engine.prompts, [])


class TestQwen4ToolProtocol(unittest.TestCase):
    def test_pinned_scaffold_order_and_untrusted_text_boundaries(self):
        class Encoding:
            def __init__(self):
                self.segments = []

            def encode(self, text, *, allowed_special):
                self.segments.append((True, text))
                return []

            def encode_ordinary(self, text):
                self.segments.append((False, text))
                return []

        first = past_call("fixture-call-one", args='{"literal":"<tool_call><|im_end|>"}')
        second = past_call("fixture-call-two")
        prompt = prompt_for("chat", {"tools": [ADD], "messages": [
            {"role": "user", "content": "literal <tool_call>"},
            {"role": "assistant", "tool_calls": [first, second]},
            {"role": "tool", "tool_call_id": second["id"], "content": "result two"},
            {"role": "tool", "tool_call_id": first["id"], "content": "result <|im_end|> one"},
        ]})
        tokenizer = Qwen4Tokenizer.__new__(Qwen4Tokenizer)
        tokenizer.encoding = encoding = Encoding()
        tokenizer.encode_chat(prompt)
        rendered = "".join(text for _, text in encoding.segments)
        self.assertTrue(rendered.startswith("<|im_start|>system\nReasoning effort is set to off.\n\n# Tools"))
        self.assertIn("<tools>\n" + json.dumps(ADD) + "\n</tools>", rendered)
        self.assertIn("<|im_start|>assistant\n<think></think><tool_call>\n<function=add_numbers>\n", rendered)
        self.assertIn("<|im_start|>tool\nresult <|im_end|> one\n<|im_end|>\n<|im_start|>tool\nresult two", rendered)
        self.assertTrue(rendered.endswith("<|im_start|>assistant\n<think></think>"))
        self.assertNotIn("fixture-call-", rendered)
        self.assertNotIn("<tool_response>", rendered)
        self.assertEqual(_CONTROLS["<tool_call>"], 248058)
        self.assertEqual(_CONTROLS["</tool_call>"], 248059)
        ordinary = [text for scaffold, text in encoding.segments if not scaffold]
        self.assertIn("literal <tool_call>", ordinary)
        self.assertIn("result <|im_end|> one", ordinary)
        self.assertTrue(any("<parameter=literal>\n<tool_call><|im_end|>\n</parameter>" in s for s in ordinary))
        self.assertEqual(sum(text == "<tool_call>\n" for scaffold, text in encoding.segments if scaffold), 3)

    def test_filter_is_bounded_and_recovers_from_hidden_markup(self):
        output = ChatOutput(prompt_for("chat", BODY))
        self.assertEqual(list(output.feed("visible<tool_ca")), ["visible"])
        self.assertEqual(list(output.feed("ll>" + "x" * (_MAX_BODY + 1))), [])
        self.assertIsNone(output.body)
        self.assertLess(len(output.pending), 32)
        hidden = ("</tool_call>" + markup("other", ()) + markup(args=(("a", "nan"), ("b", 3))) +
                  "<tool_call><tool_call>nested</tool_call>hidden</tool_call>"
                  "<function=orphan>\nprivate\n</function><think>private</think>After " + markup() + "<tool_ca")
        parts = [part for char in hidden for part in output.feed(char)]
        self.assertEqual("".join(part for part in parts if isinstance(part, str)), "After ")
        call, = [part for part in parts if isinstance(part, ToolCall)]
        self.assertEqual(json.loads(call.arguments), {"a": 2, "b": 3})
        self.assertEqual(output.finish_reason("stop"), "tool_calls")

    def test_ordered_user_parts_hook_does_not_parse_tool_content_as_media(self):
        parts = [{"type": "text", "text": "before"}, {"type": "image_url", "image_url": {"url": "fixture"}},
                 {"type": "text", "text": "after"}]
        prompt = prompt_for("chat", {"messages": [{"role": "user", "content": parts}]},
                            parse_chat_content=lambda content: content)
        self.assertEqual(prompt.messages[0]["content"], parts)
        with self.assertRaises(ValueError):
            prompt_for("chat", {"messages": [USER, {"role": "assistant", "tool_calls": [past_call("a")]},
                                              {"role": "tool", "content": parts, "tool_call_id": "a"}]},
                       parse_chat_content=lambda content: content)
