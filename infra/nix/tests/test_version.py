import json
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_version

OLD = "1" * 40
TIP = "b" * 40
NOW = 1_800_000_000


class VersionTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = root / "range-version.json"
        self.enterContext(patch.object(range_version, "VERSION", self.path))

    def test_readers_see_only_complete_public_snapshots(self):
        range_version.publish(None, TIP, NOW)
        with self.path.open() as reader:
            range_version.publish(OLD, TIP, NOW + 1)
            self.assertEqual(
                json.load(reader), {"deployed": None, "latest": TIP, "checked_at": NOW}
            )
        self.assertEqual(
            json.loads(self.path.read_text()),
            {"deployed": OLD, "latest": TIP, "checked_at": NOW + 1},
        )
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o644)

    def test_invalid_inputs_cannot_replace_the_last_snapshot(self):
        range_version.publish(OLD, TIP, NOW)
        previous = self.path.read_bytes()
        for values in (
            ({"sha": OLD}, TIP, NOW),
            (OLD + "\n", TIP, NOW),
            (OLD, None, NOW),
            (OLD, TIP.upper(), NOW),
            (OLD, TIP[:7], NOW),
            (OLD, TIP, True),
            (OLD, TIP, -1),
            (OLD, TIP, 1.5),
        ):
            with self.subTest(values=values):
                range_version.publish(*values)
                self.assertEqual(self.path.read_bytes(), previous)

    def test_publish_failure_is_nonfatal_and_retryable(self):
        range_version.publish(OLD, TIP, NOW)
        previous = self.path.read_bytes()
        with patch.object(Path, "replace", side_effect=OSError):
            range_version.publish(TIP, TIP, NOW + 1)
        self.assertEqual(self.path.read_bytes(), previous)
        range_version.publish(TIP, TIP, NOW + 2)
        self.assertEqual(json.loads(self.path.read_text())["deployed"], TIP)
