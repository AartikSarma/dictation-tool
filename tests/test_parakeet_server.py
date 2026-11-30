#!/usr/bin/env python3
"""Tests parakeet_server.py's HTTP handling with a fake model (no MLX needed).
Sends the same multipart request dictate.sh sends, via curl."""
import os, subprocess, sys, tempfile, threading
from http.server import HTTPServer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from parakeet_server import make_handler

seen = {}
def fake_transcribe(path):
    with open(path, "rb") as f:
        seen["audio"] = f.read()
    return "hello from parakeet"

server = HTTPServer(("127.0.0.1", 0), make_handler(fake_transcribe))
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_port}/inference"

audio = os.urandom(48000) + b"\r\n--boundary-like\r\n" + bytes(range(256))
with tempfile.NamedTemporaryFile(suffix=".wav") as f:
    f.write(audio); f.flush()
    out = subprocess.run(["curl", "-sS", "-F", f"file=@{f.name}",
                          "--form-string", "response_format=json",
                          "--form-string", "prompt=ARDS, PEEP", url],
                         capture_output=True, text=True).stdout
bad = subprocess.run(["curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}",
                      "-F", "x=1", url], capture_output=True, text=True).stdout

checks = [
    ("returns whisper-style JSON", out == '{"text": "hello from parakeet"}'),
    ("binary audio arrives byte-for-byte", seen.get("audio") == audio),
    ("request without a file field gets 400", bad == "400"),
]
for desc, ok in checks:
    print(("ok   " if ok else "FAIL ") + desc)
sys.exit(0 if all(ok for _, ok in checks) else 1)
