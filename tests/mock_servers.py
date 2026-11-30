#!/usr/bin/env python3
"""Stand-ins for whisper-server, the Anthropic Messages API and llama-server,
for tests.

Serves POST /inference, /v1/messages and /v1/chat/completions on
127.0.0.1:<port>. The test writes the scenario name to <dir>/scenario (and
<dir>/local_scenario for llama-server) before each run; every request is
saved to <dir>/last_<endpoint>.json so the test can check its shape.
"""
import email.parser
import email.policy
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, workdir = int(sys.argv[1]), sys.argv[2]

TRANSCRIPT = " Um, so the patient, uh, has ARDS [BLANK_AUDIO] and the the PEEP is ten. "


def scenario(name="scenario"):
    with open(f"{workdir}/{name}") as f:
        return f.read().strip()


CLEAN = "The patient has ARDS, and the PEEP is 10."
LOCAL_TEXT = {
    "ok": CLEAN,
    "tags": f"<transcript>{CLEAN}</transcript>\n",
    "think": f"<think>\nThe user wants a cleanup.\n</think>\n\n{CLEAN}",
    "refusal": "Sorry, I can't help with that request.",
    "answer": "Sure! ARDS is acute respiratory distress syndrome, a form of lung injury.",
    "short": "The patient.",
    "rambling": "The patient has ARDS and the PEEP is ten. " * 10,
    "empty": "",
}


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        s = scenario()
        if self.path == "/inference":
            head = b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n"
            msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(head + body)
            fields = {}
            for part in msg.iter_parts():
                name = part.get_param("name", header="content-disposition")
                data = part.get_payload(decode=True)
                fields[name] = len(data) if name == "file" else data.decode()
            self.save("inference", fields)
            text = "" if s == "silence" else ("[BLANK_AUDIO]" if s == "blank" else TRANSCRIPT)
            return self.reply(200, {"text": text})

        if self.path == "/v1/chat/completions":
            req = json.loads(body)
            self.save("chat", {"headers": {k.lower(): v for k, v in self.headers.items()},
                               "body": req})
            s = scenario("local_scenario")
            if s == "hang":
                time.sleep(3)
            if s == "loading":
                return self.reply(503, {"error": {"code": 503, "message": "Loading model",
                                                  "type": "unavailable_error"}})
            finish = "length" if s == "length" else "stop"
            return self.reply(200, {
                "id": "chatcmpl-test", "object": "chat.completion", "model": "local",
                "choices": [{"index": 0, "finish_reason": finish,
                             "message": {"role": "assistant",
                                         "content": LOCAL_TEXT.get(s, CLEAN)}}],
                "usage": {"prompt_tokens": 300, "completion_tokens": 15},
            })

        if self.path == "/v1/messages":
            req = json.loads(body)
            self.save("messages", {"headers": {k.lower(): v for k, v in self.headers.items()},
                                   "body": req})
            if s == "timeout":
                time.sleep(3)
            if s == "http500":
                return self.reply(500, {"type": "error",
                                        "error": {"type": "api_error", "message": "boom"}})
            if s == "refusal":
                return self.reply(200, {"content": [], "stop_reason": "refusal",
                                        "stop_details": {"type": "refusal", "category": "cyber"}})
            text = "The patient has ARDS, and the PEEP is 10."
            if s == "rambling":
                text = "Sure! Here is a detailed explanation. " * 20
            return self.reply(200, {
                "id": "msg_test", "type": "message", "role": "assistant",
                "model": req["model"], "stop_reason": "end_turn",
                "content": [{"type": "thinking", "thinking": "", "signature": "x"},
                            {"type": "text", "text": text}],
                "usage": {"input_tokens": 300, "output_tokens": 15},
            })
        self.reply(404, {})

    def save(self, name, obj):
        with open(f"{workdir}/last_{name}.json", "w") as f:
            json.dump(obj, f)

    def reply(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except BrokenPipeError:  # client gave up (the timeout test)
            pass

    def log_message(self, *a):
        pass


ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
