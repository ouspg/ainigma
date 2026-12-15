"""Second public HTTP fixture for verifying release and build routing."""

import json
import os
import signal
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Handler(BaseHTTPRequestHandler):
    timeout = 2

    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path == "/health/ready":
            self.send_response(204)
            self.end_headers()
            return
        if self.path == "/ready":
            value = {"ready": True, "fixture": "secondary"}
        elif self.path == "/":
            value = {"answer": Path("/private/answer").read_text(encoding="ascii")}
        else:
            self.send_error(404)
            return
        body = json.dumps(value).encode("ascii")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


remaining = int(os.environ["AINIGMA_DEADLINE_EPOCH"]) - time.time()
if remaining <= 0:
    raise SystemExit(1)
signal.setitimer(signal.ITIMER_REAL, remaining)
with HTTPServer(("0.0.0.0", 8181), Handler) as server:
    server.serve_forever()
