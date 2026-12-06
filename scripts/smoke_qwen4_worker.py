#!/usr/bin/env python3
"""Opt-in test: a real local oQ4e checkpoint over worker IPC and HTTP.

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


def run(checkpoint: Path, tmp: Path) -> None:
    repo = Path(__file__).resolve().parents[1]
    profile = json.loads((repo / "profiles/models/oq4e.json").read_text())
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
    env = dict(os.environ)
    env.update(SUMIRE_DEV_STUB_ENGINE="0", SUMIRE_ROOT=str(root), SUMIRE_IPC_FD="0",
               SUMIRE_PACKAGE_PATH=str(repo), SUMIRE_CONTRACTS_DIR=str(repo / "contracts"),
               SUMIRE_PROFILES_DIR=str(repo / "profiles"), SUMIRE_INSTALLATION_ID=installation,
               SUMIRE_CONFIG_PATH=str(root / "Config/current.json"), SUMIRE_PORT=str(port), SUMIRE_HOST="127.0.0.1",
               SUMIRE_API_KEY_SHA256=hashlib.sha256(key.encode()).hexdigest(), HF_HOME=str(tmp / "hf"),
               HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    child, parent = socket.socketpair()
    with child, parent:
        parent.settimeout(90)
        with subprocess.Popen([sys.executable, "-B", "-m", "sumire.runtime.bootstrap"],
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
                    result = json.loads(response.read())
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
    args = parser.parse_args()
    with TemporaryDirectory(prefix="sumire-worker-smoke-") as tmp:
        run(args.model.resolve(strict=True), Path(tmp))


if __name__ == "__main__":
    main()
