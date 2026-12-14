"""Exercise framed worker boundaries with disposable processes, not user projects."""
import io
import json
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import time

import pytest

from AudioEngine import worker_main


ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / "NativeWorkers/build/PluginWorker_artefacts/PluginWorker"


def exchange(proc, request):
    raw = json.dumps(request).encode()
    proc.stdin.write(struct.pack("<I", len(raw)) + raw)
    proc.stdin.flush()
    deadline = time.monotonic() + 8

    def exact(count):
        data = bytearray()
        while len(data) < count:
            ready, _, _ = select.select([proc.stdout], [], [], max(0, deadline - time.monotonic()))
            if not ready:
                raise TimeoutError("Worker did not respond")
            block = os.read(proc.stdout.fileno(), count - len(data))
            if not block:
                raise EOFError("Worker exited before replying")
            data.extend(block)
        return bytes(data)

    size, = struct.unpack("<I", exact(4))
    assert 0 < size <= 1_048_576
    return json.loads(exact(size))


@pytest.fixture(params=["python", "native"])
def process(request):
    if request.param == "native" and not NATIVE.is_file():
        pytest.skip("Native worker must be built for the native protocol check")
    command = [sys.executable, "-m", "AudioEngine.worker_main"] if request.param == "python" else [str(NATIVE)]
    env = dict(os.environ, AUDIOSTUDIO_LAUNCH_TOKEN="qa-protocol-secret")
    proc = subprocess.Popen(command, cwd=ROOT, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        yield proc
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait(timeout=5)
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            pipe.close()


def test_rejected_shutdown_cannot_disclose_token_or_end_session(process):
    rejected = exchange(process, {"op": "shutdown", "seq": 1, "launchToken": "wrong"})
    assert rejected["ok"] is False
    assert rejected.get("launchToken") != "qa-protocol-secret"
    hello = exchange(process, {"op": "hello", "seq": 2, "launchToken": "qa-protocol-secret"})
    assert hello["ok"] is True and hello["seq"] == 2


def test_authenticated_shutdown_keeps_correlation_and_exits(process):
    result = exchange(process, {"op": "shutdown", "seq": 9, "launchToken": "qa-protocol-secret"})
    assert result["ok"] is True and result["seq"] == 9
    assert result["launchToken"] == "qa-protocol-secret"
    assert process.wait(timeout=5) == 0


@pytest.mark.parametrize("value", [float("nan"), float("inf"), "x" * 1_048_576])
def test_invalid_outbound_frame_writes_no_partial_message(monkeypatch, value):
    target = io.BytesIO()
    monkeypatch.setattr(worker_main.sys, "stdout", type("Stream", (), {"buffer": target})())
    with pytest.raises(ValueError):
        worker_main._write_frame({"value": value})
    assert target.getvalue() == b""


@pytest.mark.parametrize("value", [[], 4, None, "text"])
def test_inbound_frame_must_be_an_object(monkeypatch, value):
    raw = json.dumps(value).encode()
    monkeypatch.setattr(worker_main.sys, "stdin", type("Stream", (), {"buffer": io.BytesIO(struct.pack("<I", len(raw)) + raw)})())
    with pytest.raises(ValueError):
        worker_main._read_frame()
