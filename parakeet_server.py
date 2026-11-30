#!/usr/bin/env python3
"""Optional Parakeet transcription server for dictation.

Speaks the same API as whisper.cpp's whisper-server (POST /inference with a
multipart "file" field, JSON reply {"text": ...}), so dictate.sh works
unchanged. It loads the model once and keeps it in memory, listens on
127.0.0.1 only, and handles one clip at a time.

Needs: pip install parakeet-mlx (which also needs `brew install ffmpeg`).
Usage: parakeet_server.py [--port 8178] [--model mlx-community/parakeet-tdt-0.6b-v2]
"""
import argparse
import email.parser
import email.policy
import json
import sys
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


def audio_from_multipart(content_type, body):
    """Return the bytes of the "file" field from a multipart/form-data body."""
    head = b"Content-Type: " + content_type.encode() + b"\r\n\r\n"
    msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(head + body)
    for part in msg.iter_parts():
        if part.get_param("name", header="content-disposition") == "file":
            return part.get_payload(decode=True)
    return None


def make_handler(transcribe):
    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            if self.path != "/inference":
                return self.reply(404, {"error": "not found"})
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            audio = audio_from_multipart(self.headers.get("Content-Type", ""), body)
            if not audio:
                return self.reply(400, {"error": "no file field"})
            with tempfile.NamedTemporaryFile(suffix=".wav") as f:
                f.write(audio)
                f.flush()
                start = time.monotonic()
                text = transcribe(f.name)
            print(f"transcribed in {time.monotonic() - start:.2f}s", file=sys.stderr)
            self.reply(200, {"text": text})

        def reply(self, code, obj):
            data = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):  # no per-request logging
            pass

    return Handler


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8178)
    ap.add_argument("--model", default="mlx-community/parakeet-tdt-0.6b-v2")
    args = ap.parse_args()

    from parakeet_mlx import from_pretrained  # imported here so tests can skip it

    model = from_pretrained(args.model)
    server = HTTPServer(("127.0.0.1", args.port),
                        make_handler(lambda path: model.transcribe(path).text))
    print(f"parakeet ({args.model}) listening on 127.0.0.1:{args.port}", file=sys.stderr)
    server.serve_forever()


if __name__ == "__main__":
    main()
