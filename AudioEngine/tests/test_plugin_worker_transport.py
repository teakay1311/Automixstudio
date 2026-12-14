"""Bounded IPC checks using a disposable worker, never a user's plugin data."""
import os
from pathlib import Path
import shlex
import signal
import sys
import time

import pytest

from AudioEngine.plugin_probe import PluginWorkerClient


def worker(tmp_path, mode):
    impl = tmp_path / "worker_impl.py"
    impl.write_text('''import json,os,struct,sys,time
mode = ''' + repr(mode) + '''
if mode=="unread":time.sleep(0.6)
while True:
 header=sys.stdin.buffer.read(4)
 if not header: break
 size=struct.unpack("<I",header)[0]
 req=json.loads(sys.stdin.buffer.read(size))
 if mode=="slow":time.sleep(0.6)
 result={"ok":True,"launchToken":os.environ["AUDIOSTUDIO_LAUNCH_TOKEN"],"seq":req.get("seq",0)}
 if mode=="token":result["launchToken"]="wrong-token"
 if mode=="seq":result["seq"]+=1
 if mode=="oversize":sys.stdout.buffer.write(struct.pack("<I",1048577));sys.stdout.buffer.flush();break
 if mode=="truncated":sys.stdout.buffer.write(struct.pack("<I",20)+b"{}");sys.stdout.buffer.flush();break
 raw=json.dumps(result).encode();frame=struct.pack("<I",len(raw))+raw
 if mode=="chunked":
  for byte in frame:os.write(sys.stdout.fileno(),bytes([byte]));time.sleep(0.001)
 else:sys.stdout.buffer.write(frame);sys.stdout.buffer.flush()
 if req["op"]=="shutdown":break
''')
    script = tmp_path / "worker"
    script.write_text(f"#!/bin/sh\nexec {shlex.quote(sys.executable)} {shlex.quote(str(impl))} \"$@\"\n")
    script.chmod(0o700)
    return script


def stop(client):
    if client.proc.poll() is None:
        client.proc.kill()
    client.proc.wait(timeout=2)
    for handle in (client.proc.stdin, client.proc.stdout):
        if handle and not handle.closed:
            handle.close()


def test_cleanup_reaps_child_if_group_signal_is_denied(tmp_path, monkeypatch):
    client = PluginWorkerClient(worker(tmp_path, "slow"))
    def deny_group_signal(*args):
        raise PermissionError("group signal unavailable")
    monkeypatch.setattr(os, "killpg", deny_group_signal)
    try:
        client._stop()
        assert client.proc.poll() is not None
        assert client.proc.stdin.closed and client.proc.stdout.closed
    finally:
        stop(client)


@pytest.mark.parametrize("mode", ["slow", "unread"])
def test_plugin_timeout_stops_the_worker_instead_of_waiting_for_late_success(tmp_path, mode):
    client = PluginWorkerClient(worker(tmp_path, mode))
    client.timeout_seconds = 0.1
    start = time.monotonic()
    try:
        with pytest.raises(TimeoutError):
            if mode == "slow":
                client.hello()
            else:
                client.set_state("x" * 500000)
        assert time.monotonic() - start < 0.5
        assert client.proc.poll() is not None
    finally:
        stop(client)


@pytest.mark.parametrize("mode", ["oversize", "truncated", "token", "seq"])
def test_invalid_plugin_frame_invalidates_the_session(tmp_path, mode):
    client = PluginWorkerClient(worker(tmp_path, mode))
    try:
        with pytest.raises(RuntimeError):
            client.hello()
        assert client.proc.poll() is not None
    finally:
        stop(client)


def test_chunked_frames_and_oversized_requests_keep_a_healthy_session(tmp_path):
    client = PluginWorkerClient(worker(tmp_path, "chunked"))
    try:
        assert client.hello()["ok"] is True
        with pytest.raises(ValueError):
            client.set_state("x" * 1048576)
        assert client.hello()["ok"] is True
        assert client.shutdown()["ok"] is True
    finally:
        stop(client)
