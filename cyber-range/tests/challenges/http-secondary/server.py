"""Serve static test receipts with a distinct HTTP readiness contract."""

from http.server import HTTPServer, SimpleHTTPRequestHandler
from pathlib import Path


class Handler(SimpleHTTPRequestHandler):
    timeout = 2

    def __init__(self, *args):
        super().__init__(*args, directory=Path(__file__).with_name("site"))

    def do_GET(self):
        if self.path == "/health/ready":
            self.send_response(204)
            self.end_headers()
            return
        super().do_GET()


if __name__ == "__main__":
    with HTTPServer(("0.0.0.0", 8181), Handler) as server:
        server.serve_forever()
