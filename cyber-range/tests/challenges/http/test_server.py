"""Exercise the neutral fixture over HTTP using real, temporary receipt files."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import unittest
from urllib.error import HTTPError
from urllib.request import urlopen

from server import Fixture, Handler


class FixtureTests(unittest.TestCase):
    def setUp(self):
        self.directory = TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.receipts = Path(self.directory.name)
        self.server = Fixture(("127.0.0.1", 0), Handler)
        self.server.receipt_directory = self.receipts
        self.thread = Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.01})
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.origin = "http://127.0.0.1:" + str(self.server.server_port)

    def stop_server(self):
        self.server.shutdown()
        self.thread.join(timeout=2)
        self.server.server_close()
        self.assertFalse(self.thread.is_alive())

    def get(self, path, status=200):
        try:
            response = urlopen(self.origin + path, timeout=2)
        except HTTPError as error:
            response = error
        with response:
            self.assertEqual(response.status, status)
            self.assertEqual(response.headers["Cache-Control"], "no-store")
            self.assertEqual(response.headers["X-Content-Type-Options"], "nosniff")
            return response.headers, response.read()

    def test_browser_assets_do_not_embed_receipts(self):
        answer = "flag{" + "1" * 64 + "}"
        (self.receipts / "ainigma-flag").write_text(answer)
        headers, page = self.get("/app")
        self.assertEqual(headers.get_content_type(), "text/html")
        self.assertIn("script-src 'self'", headers["Content-Security-Policy"])
        self.assertIn(b'id="reveal-receipt"', page)
        self.assertNotIn(answer.encode(), page)
        headers, script = self.get("/app.js")
        self.assertEqual(headers.get_content_type(), "text/javascript")
        self.assertNotIn(answer.encode(), script)
        _, body = self.get("/")
        self.assertEqual(json.loads(body), {"answer": answer})
        _, body = self.get("/ready")
        self.assertEqual(json.loads(body), {"ready": True})

    def test_unavailable_and_invalid_receipts_fail_closed(self):
        self.get("/", 503)
        self.get("/ready", 503)
        (self.receipts / "ainigma-flag").write_text("invalid")
        self.get("/", 503)
        self.get("/ready", 503)
        self.get("/unknown", 404)

    def test_staged_receipts_keep_the_existing_contract(self):
        answers = {"first": "flag{" + "2" * 64 + "}", "second": "flag{" + "3" * 64 + "}"}
        (self.receipts / "ainigma-flags.json").write_text(json.dumps(answers))
        _, body = self.get("/")
        self.assertEqual(json.loads(body), answers)

    def test_malformed_stage_files_fail_closed(self):
        for value in ([], {"first": 1}, {"first": None}, {"first": "invalid"}):
            with self.subTest(value=value):
                (self.receipts / "ainigma-flags.json").write_text(json.dumps(value))
                self.get("/", 503)
        (self.receipts / "ainigma-flag").write_bytes(b"\xff")
        self.get("/", 503)


if __name__ == "__main__":
    unittest.main()
