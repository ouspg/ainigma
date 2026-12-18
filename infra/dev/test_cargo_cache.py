import fcntl
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "cargo_cache", Path(__file__).with_name("cargo-cache.py")
)
cache = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cache)


class CargoCacheTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        profile = cache.directory(self.root / "target") / "debug"
        (profile / ".fingerprint").mkdir(parents=True)
        (profile / "deps").mkdir()
        self.dependency = profile / "deps" / "libwarm.rlib"
        self.dependency.write_bytes(b"warm")
        self.session = profile / "incremental" / "warm"
        self.session.mkdir(parents=True)
        self.disk = self.enterContext(patch.object(cache.shutil, "disk_usage")).return_value
        self.disk.free = 3 * cache.GIB
        self.allocated = self.enterContext(patch.object(cache, "allocated", return_value=cache.GIB))
        self.enterContext(patch("sys.stderr", new_callable=io.StringIO))

    def test_warm_commands_reuse_dependencies_and_skip_repeated_scans(self):
        cache.collect(self.root, 8 * cache.GIB)
        cache.collect(self.root, 8 * cache.GIB)
        self.allocated.assert_called_once_with(self.root)
        # A fresh sweep in the gap between the trigger and recovery target
        # must also leave warm artifacts intact.
        self.disk.free = 2 * cache.GIB
        cache.collect(self.root, 8 * cache.GIB, force=True)
        self.assertTrue(self.session.exists())
        self.assertTrue(self.dependency.exists())

    def test_emergency_ignores_recent_check_and_preserves_published_files(self):
        published = self.root / "target" / "debug" / "worker"
        published.hardlink_to(self.dependency)
        spare = self.dependency.with_suffix(".rmeta")
        spare.write_bytes(b"disposable")
        cache.collect(self.root, 8 * cache.GIB)
        self.disk.free = 2 * cache.GIB - 1
        cache.collect(self.root, 8 * cache.GIB)
        self.assertFalse(self.session.exists())
        self.assertFalse(spare.exists())
        self.assertEqual(published.read_bytes(), b"warm")
        self.assertTrue(self.dependency.exists())

    def test_lowering_budget_triggers_a_sweep_even_with_a_recent_check(self):
        self.allocated.return_value = 2 * cache.GIB
        cache.collect(self.root, 8 * cache.GIB)
        cache.collect(self.root, cache.GIB)
        self.assertFalse(self.session.exists())
        self.assertTrue(self.dependency.exists())

    def test_explicit_gc_waits_for_active_build_and_ignores_recent_check(self):
        cache.collect(self.root, 8 * cache.GIB)
        os.utime(self.session, (0, 0))
        usage = cache.directory(self.root / "locks") / "usage"
        with usage.open("a") as active, patch.dict(os.environ, clear=True):
            fcntl.flock(active, fcntl.LOCK_SH)

            def finish_build(_delay):
                self.assertTrue(self.session.exists())
                fcntl.flock(active, fcntl.LOCK_UN)

            with patch.object(cache.time, "sleep", side_effect=finish_build) as wait:
                cache.main(self.root, None, ["ainigma-cache"])
            wait.assert_called_once()
        self.assertFalse(self.session.exists())
        self.assertTrue(self.dependency.exists())

    def test_explicit_gc_reports_timeout_instead_of_skipping_maintenance(self):
        usage = cache.directory(self.root / "locks") / "usage"
        with usage.open("a") as active, patch.dict(os.environ, clear=True):
            fcntl.flock(active, fcntl.LOCK_SH)
            with (
                patch.object(cache.time, "monotonic", side_effect=[0, 601]),
                self.assertRaisesRegex(SystemExit, "timed out"),
            ):
                cache.main(self.root, None, ["ainigma-cache"])
        self.allocated.assert_not_called()

    def test_shared_lease_survives_exec(self):
        # Stand in for Cargo and attempt a second lock from the exec'd process.
        probe = """
import fcntl
with open("locks/usage") as lock:
    fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        pass
    else:
        raise SystemExit("maintenance can run during a build")
"""
        result = subprocess.run(
            [sys.executable, cache.__file__, self.root, sys.executable, "-c", probe],
            cwd=self.root,
            env={"PATH": os.environ["PATH"]},
            check=False,
            capture_output=True,
            text=True,
            timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
