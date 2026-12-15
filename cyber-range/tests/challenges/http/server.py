"""Harmless local evaluation fixture. Only the authenticated gateway serves clients."""

import json
import os
import re
import signal
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


def exit_fixture(_signum, _frame):
    raise SystemExit(0)


class Fixture(HTTPServer):
    receipt_directory = Path("/private")
    variant = ""

    def handle_error(self, request, client_address):
        # A dropped or malformed exchange must never print request data.
        request.close()


class Handler(BaseHTTPRequestHandler):
    timeout = 2

    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path in ("/app", "/app.js"):
            name, content_type = {
                "/app": ("app.html", "text/html; charset=utf-8"),
                "/app.js": ("app.js", "text/javascript; charset=utf-8"),
            }[self.path]
            content = Path(__file__).with_name(name).read_bytes()
            if self.path == "/app":
                content = content.replace(b"{{variant}}", self.server.variant.encode("ascii"))
            self.respond_bytes(200, content, content_type)
            return
        if self.path not in ("/", "/ready"):
            self.respond(404, {})
            return
        try:
            try:
                with (self.server.receipt_directory / "ainigma-flag").open("rb") as source:
                    answers = {"answer": source.read(71).decode("ascii")}
            except FileNotFoundError:
                with (self.server.receipt_directory / "ainigma-flags.json").open("rb") as source:
                    answers = json.loads(source.read(16384))
        except (OSError, ValueError):
            answers = {}
        if not isinstance(answers, dict) or not answers or not all(
            isinstance(flag, str) and re.fullmatch(r"flag\{[0-9a-f]{64}\}", flag)
            for flag in answers.values()
        ):
            self.respond(503, {})
        elif self.path == "/ready":
            self.respond(200, {"ready": True})
        else:
            self.respond(200, answers)

    def respond(self, status, value):
        body = json.dumps(value).encode("ascii")
        self.respond_bytes(status, body, "application/json")

    def respond_bytes(self, status, body, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'",
        )
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["first"], ["second"]):
        raise SystemExit("Unknown fixture variant")
    signal.signal(signal.SIGTERM, exit_fixture)
    signal.signal(signal.SIGALRM, exit_fixture)
    # Enforce the absolute deadline even if the worker exits or loses its DB.
    remaining = int(os.environ["AINIGMA_DEADLINE_EPOCH"]) - time.time()
    if remaining <= 0:
        raise SystemExit(1)
    signal.setitimer(signal.ITIMER_REAL, remaining)
    with Fixture(("0.0.0.0", 8080), Handler) as server:
        if len(sys.argv) == 2:
            server.variant = sys.argv[1]
        server.serve_forever()
