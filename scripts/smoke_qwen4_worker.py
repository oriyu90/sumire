#!/usr/bin/env python3
"""Opt-in test: a real local Qwen4 checkpoint over worker IPC and HTTP.

Run via ``python -m scripts.smoke_qwen4_worker /path/to/model-copy``.
Use a disposable copy of the checkpoint, not the original.
"""

import argparse
import hashlib
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import secrets
import socket
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from uuid import uuid4


def run(checkpoint: Path, tmp: Path, resources: Path | None = None, full: bool = False, mtp: bool = False, variant: str = "oq4e") -> None:
    repo = resources or Path(__file__).resolve().parents[1]
    executable = sys.executable
    profile = json.loads((repo / "profiles" / "models" / f"{variant}.json").read_text())
    variant = profile["variant"]
    root = tmp / "sumire-dev"
    model = root / "Models" / variant / profile["revision"]
    model.parent.mkdir(parents=True)
    model.symlink_to(checkpoint, target_is_directory=True)
    marker = root / "Ownership" / "installation.json"
    marker.parent.mkdir()
    installation = str(uuid4())
    marker.write_text(json.dumps({"schema": 1, "product_id": "sumire", "installation_id": installation}))
    key = secrets.token_urlsafe(32)
    with socket.socket() as port_probe:
        port_probe.bind(("127.0.0.1", 0))
        port = port_probe.getsockname()[1]
    env = {key: os.environ[key] for key in ("PATH", "HOME", "TMPDIR", "PYTHONHOME", "PYTHONPATH") if key in os.environ}
    if resources:
        python_root = resources / "Python"
        cpython = python_root / "cpython-3.11"
        site_packages = python_root / "framework-mlx-base/lib/python3.11/site-packages"
        executable = str(cpython / "bin/python3.11")
        env.update(PYTHONHOME=str(cpython), PYTHONPATH=f"{resources}:{site_packages}")
    env.update(PYTHONNOUSERSITE="1", SUMIRE_DEV_STUB_ENGINE="0", SUMIRE_ROOT=str(root), SUMIRE_IPC_FD="0",
               SUMIRE_PACKAGE_PATH=str(repo), SUMIRE_CONTRACTS_DIR=str(repo / "contracts"),
               SUMIRE_PROFILES_DIR=str(repo / "profiles"), SUMIRE_INSTALLATION_ID=installation,
               SUMIRE_CONFIG_PATH=str(root / "Config/current.json"), SUMIRE_PORT=str(port), SUMIRE_HOST="127.0.0.1",
               SUMIRE_API_KEY_SHA256=hashlib.sha256(key.encode()).hexdigest(), HF_HOME=str(tmp / "hf"),
               HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    child, parent = socket.socketpair()
    with child, parent:
        parent.settimeout(90)
        with subprocess.Popen([executable, "-B", "-m", "sumire.runtime.bootstrap"],
                              stdin=child, env=env, cwd=repo) as proc:
            child.close()
            stream = parent.makefile("rb")

            def receive():
                length = struct.unpack(">I", stream.read(4))[0]
                assert 0 < length <= 256 * 1024
                return json.loads(stream.read(length))

            pending = []

            def send(method, params=None):
                request_id = str(uuid4())
                packet = json.dumps({"protocol_version": 1, "kind": "request", "id": request_id,
                                     "method": method, "params": params or {}}).encode()
                parent.sendall(struct.pack(">I", len(packet)) + packet)
                while (frame := receive()).get("id") != request_id:
                    pending.append(frame)
                assert frame["ok"], frame.get("error")
                return frame["result"]

            def http(method, path, body=None, auth=True, status=200):
                conn = HTTPConnection("127.0.0.1", port, timeout=90)
                headers = {"Content-Type": "application/json"}
                if auth:
                    headers["Authorization"] = f"Bearer {key}"
                try:
                    conn.request(method, path, None if body is None else json.dumps(body), headers)
                    response = conn.getresponse()
                    wire = response.read()
                    mime = response.headers.get("content-type", "")
                    result = wire.decode() if mime.startswith("text/event-stream") else json.loads(wire)
                    assert response.status == status, (response.status, result)
                    return result
                finally:
                    conn.close()

            try:
                assert receive()["event"] == "runtime.ready"
                http("GET", "/health", auth=False)
                http("GET", "/v1/models", auth=False, status=401)
                assert http("GET", "/v1/models")["data"] == []
                assert send("engine.prepare", {"variant": variant})["state"] == "loading"
                while True:
                    event = pending.pop(0) if pending else receive()
                    if event.get("event") == "engine.ready":
                        break
                    assert event.get("phase") != "failed", event.get("progress")
                assert http("GET", "/v1/models")["data"][0]["id"] == variant
                result = http("POST", "/v1/chat/completions", {
                    "model": variant, "max_tokens": 12, "temperature": 0,
                    "messages": [{"role": "user", "content": "What is 1 + 1? Answer with only the number."}],
                })
                answer = result["choices"][0]["message"]["content"].strip()
                assert answer in {"2", "2."}, answer
                assert result["usage"]["completion_tokens"] > 0
                if full:
                    line = "What is 1 + 1? Answer with only the number."
                    cases = [
                        ("/v1/chat/completions", {"messages": [{"role": "user", "content": line}]}, "[DONE]"),
                        ("/v1/completions", {"prompt": "The result of 1 + 1 is "}, "[DONE]"),
                        ("/v1/messages", {"messages": [{"role": "user", "content": [{"type": "text", "text": line}]}]}, "message_stop"),
                        ("/v1/responses", {"input": line}, "response.completed"),
                    ]
                    for route, inputs, marker in cases:
                        body = {"model": variant, "temperature": 0, **inputs}
                        body["max_output_tokens" if route.endswith("responses") else "max_tokens"] = 12
                        data = http("POST", route, body)
                        assert data["model"] == variant and data["usage"], data
                        sse = http("POST", route, {**body, "stream": True})
                        assert isinstance(sse, str) and marker in sse and "Generation interrupted" not in sse, sse
                        print(f"Verified real model JSON + SSE: {route}", flush=True)
                    http("POST", "/v1/responses", {"input": line, "store": True}, status=400)
                    interrupted = HTTPConnection("127.0.0.1", port, timeout=20)
                    try:
                        interrupted.request("POST", "/v1/chat/completions", json.dumps({
                            "messages": [{"role": "user", "content": "List the integers from 1 to 1000 one per line."}],
                            "max_tokens": 1024, "stream": True,
                        }), {"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
                        with interrupted.getresponse() as response:
                            assert response.status == 200
                            first = response.readline()
                            assert b"chat.completion.chunk" in first, first
                    finally:
                        interrupted.close()
                    again = http("POST", "/v1/chat/completions", {"max_tokens": 8, "temperature": 0,
                                 "messages": [{"role": "user", "content": line}]})
                    assert again["choices"][0]["message"]["content"].strip() in {"2", "2."}
                    print("Verified early SSE disconnect releases generation slot", flush=True)
                    before = send("runtime.hello")["config_revision"]
                    candidate = send("config.prepare", {"expected_config_revision": before,
                                     "patch": {"generation": {"max_tokens": 8}}})
                    result = send("config.apply", {"candidate_revision": candidate["candidate_revision"]})
                    assert result["effective"]["generation"]["max_tokens"] == 8
                    persisted = json.loads((root / "Config/current.json").read_text())
                    assert persisted["generation"]["max_tokens"] == 8
                    http("POST", "/v1/chat/completions", {"max_tokens": 9,
                         "messages": [{"role": "user", "content": line}]}, status=400)
                    print("Verified config apply: persisted value and HTTP limit", flush=True)
                if mtp:
                    cases = [
                        "Write the numbers 1 to 20 separated by spaces.",
                        "Quelle est la capitale du Japon ? Réponds en une phrase.",
                        "What is 1 + 1? Answer with only the number.",
                    ]

                    def fixtures():
                        outputs = []
                        for text in cases:
                            result = http("POST", "/v1/chat/completions", {"max_tokens": 8 if full else 24,
                                "temperature": 0, "messages": [{"role": "user", "content": text}]})
                            outputs.append((result["choices"][0], result["usage"]))
                        return outputs

                    assert send("runtime.status")["mtp_effective"] == "off"
                    baseline = fixtures()
                    assert send("runtime.status")["mtp_draft_calls"] == 0
                    send("engine.unload")
                    pending.clear()
                    assert send("engine.prepare", {"variant": variant, "mtp": "on"})["state"] == "loading"
                    while True:
                        event = pending.pop(0) if pending else receive()
                        if event.get("event") == "engine.ready":
                            assert event["progress"]["mtp_effective"] == "on"
                            break
                        assert event.get("phase") != "failed", event
                    assert fixtures() == baseline, "Greedy MTP ON output or usage differs from OFF"
                    state = send("runtime.status")
                    assert state["mtp_effective"] == "on" and state["mtp_draft_calls"] > 0
                    print(f"Verified MTP OFF/ON parity on three prompts; ON draft calls: {state['mtp_draft_calls']}", flush=True)
                send("engine.unload")
                assert http("GET", "/v1/models")["data"] == []
                send("worker.shutdown")
                assert proc.wait(timeout=10) == 0
                print("Qwen4 worker IPC → authenticated real HTTP generation → unload → shutdown: passed")
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                stream.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("--variant", default="oq4e", choices=("oq4e", "oq2_5e"))
    parser.add_argument("--bundle-resources", type=Path, help="Test the code and Python from a staged or mounted app")
    parser.add_argument("--full", action="store_true", help="Check all text APIs and live config apply")
    parser.add_argument("--mtp", action="store_true", help="Check draft invocation and OFF/ON output parity")
    args = parser.parse_args()
    resources = args.bundle_resources.resolve(strict=True) if args.bundle_resources else None
    with TemporaryDirectory(prefix="sumire-worker-smoke-") as tmp:
        run(args.model.resolve(strict=True), Path(tmp), resources, args.full, args.mtp, args.variant)


if __name__ == "__main__":
    main()
