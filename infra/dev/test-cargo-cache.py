"""Run with nix develop .#range -c python3 infra/dev/test-cargo-cache.py."""

import fcntl
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest


class CargoCacheTest(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.home = Path(area.name).resolve()
        self.root = self.home / ".cache/ainigma/rust"
        self.target = self.root / "target"
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            AINIGMA_RUST_CACHE=str(self.root),
            CARGO_HOME=str(self.root / "cargo"),
            CARGO_TARGET_DIR=str(self.target),
            CARGO_NET_OFFLINE="true",
        )
        self.env.pop("CARGO_BUILD_BUILD_DIR", None)
        self.env.pop("CARGO_BUILD_TARGET_DIR", None)

    def cargo(self, *args, cwd=None, reject=False, **env):
        run = subprocess.run(
            ["cargo", *args], cwd=cwd or self.home, env=self.env | env,
            capture_output=True, text=True, timeout=30,
        )
        if reject:
            self.assertNotEqual(run.returncode, 0)
            self.assertIn("ainigma cargo:", run.stderr)
        else:
            self.assertEqual(run.returncode, 0, run.stderr)
        return run.stdout.strip()

    def test_cannot_redirect_outputs(self):
        (self.home / "override.toml").write_text('[build]\nbuild-dir="other"')
        for key in ("CARGO_HOME", "CARGO_TARGET_DIR", "CARGO_BUILD_TARGET_DIR",
                    "CARGO_BUILD_BUILD_DIR", "AINIGMA_RUST_CACHE"):
            self.cargo("build", reject=True, **{key: "other"})
        for options in (
            ["--target-dir", "other"], ["--target-dir=other"], ["--build-dir=other"],
            ["--config", 'build.target-dir="other"'],
            ["--config=build.build-dir='other'"],
            ["--config", "override.toml"],
        ):
            self.cargo("build", *options, reject=True)
        self.assertFalse((self.home / "other").exists())

    def test_worktrees_share_dependencies_and_run_their_own_sources(self):
        # Write both before compiling either. A newer binary in a shared target
        # can otherwise mask different, older sources in a second checkout.
        for name in ("shared", "one", "two"):
            folder = self.home / name
            (folder / "src").mkdir(parents=True)
            (folder / "Cargo.toml").write_text(
                '[package]\nversion="0.1.0"\nedition="2024"\n' +
                ('name="shared"\n' if name == "shared" else
                 'name="demo"\n[dependencies]\nshared={path="../shared"}\n')
            )
            if name == "shared":
                (folder / "src/lib.rs").write_text('pub const PREFIX:&str="run";')
            else:
                (folder / "src/main.rs").write_text(
                    'fn main(){println!("{} ' + name + '",shared::PREFIX);}'
                )
        dependencies = []
        for name in ("one", "two", "one"):
            result = self.cargo("run", "--", "--target-dir=argument", cwd=self.home / name)
            self.assertEqual(result, "run " + name)
            artifact, = (self.target / "debug/deps").glob("libshared-*.rlib")
            dependencies.append((artifact, artifact.stat().st_mtime_ns))
        self.assertEqual(len(set(dependencies)), 1)
        config = self.home / "one/.cargo"
        config.mkdir()
        (config / "config.toml").write_text('[build]\ntarget-dir="other"\nbuild-dir="other"')
        metadata = self.cargo(
            "metadata", "--format-version=1", "--config", "net.offline=true",
            cwd=self.home / "one",
        )
        for field in ("target_directory", "build_directory"):
            self.assertEqual(json.loads(metadata)[field], str(self.target))

    def test_clippy_catches_a_different_checkout_with_older_sources(self):
        for name, body in (("good", ""), ("bad", "nonexistent_function();")):
            folder = self.home / name
            (folder / "src").mkdir(parents=True)
            (folder / "Cargo.toml").write_text(
                '[package]\nname="demo"\nversion="0.1.0"\nedition="2024"\n'
            )
            (folder / "src/main.rs").write_text("fn main(){" + body + "}")
        self.cargo("clippy", cwd=self.home / "good")
        result = subprocess.run(
            ["cargo", "clippy", "--manifest-path", "bad/Cargo.toml"], cwd=self.home,
            env=self.env, capture_output=True, text=True, timeout=30,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("nonexistent_function", result.stderr)

    def test_cleanup_respects_build_leases_and_does_not_follow_links(self):
        self.cargo("ainigma-cache")
        for profile in (self.target / "debug", self.target / "release"):
            (profile / ".fingerprint").mkdir(parents=True)
            old = profile / "incremental/old"
            old.mkdir(parents=True)
            (old / "object").write_bytes(b"x" * 8192)
            os.utime(old, (1, 1))
            (profile / "incremental/outside").symlink_to(self.home, target_is_directory=True)
        with (self.root / "locks/usage").open() as lock:
            fcntl.flock(lock, fcntl.LOCK_SH)
            self.cargo("ainigma-cache")
            self.assertTrue(old.exists())
        self.cargo("ainigma-cache")
        self.assertFalse(list(self.target.glob("*/incremental/old")))
        self.assertEqual(len(list(self.target.glob("*/incremental/outside"))), 2)

    def test_pressure_prunes_incremental_before_dependencies(self):
        policy = runpy.run_path(os.environ["AINIGMA_CARGO_POLICY"])
        self.cargo("ainigma-cache")
        profile = self.target / "debug"
        for subdir in (".fingerprint", "deps", "incremental/current"):
            (profile / subdir).mkdir(parents=True)
        session = profile / "incremental/current"
        (session / "object").write_bytes(b"x" * 1024**2)
        dep = profile / "deps/libdemo-123.rlib"
        dep.write_bytes(b"x" * 4096)
        policy["collect"](self.root, 900 * 1024, free_floor=0)
        self.assertFalse(session.exists())
        self.assertTrue(dep.exists())

    def test_dev_gc_only_expires_managed_web_outputs(self):
        project = self.root.parent / "web/0123456789abcdef"
        for name in ("teaching", "range", "other"):
            (project / name).mkdir(parents=True)
        (project / "docs").symlink_to(self.home, target_is_directory=True)
        for name in ("teaching", "other"):
            os.utime(project / name, (1, 1))
        subprocess.run(["ainigma", "dev", "gc"], env=self.env, cwd=self.home,
                       capture_output=True, check=True, timeout=30)
        self.assertTrue((self.root / "last-check").is_file())
        self.assertEqual({p.name for p in project.iterdir()}, {"range", "other", "docs"})
        self.assertTrue((project / "docs").is_symlink())

    def test_collection_counts_all_profiles_and_protects_published_outputs(self):
        policy = runpy.run_path(os.environ["AINIGMA_CARGO_POLICY"])
        self.cargo("ainigma-cache")
        for profile in (self.target / "debug", self.target / "release"):
            (profile / ".fingerprint").mkdir(parents=True)
            (profile / "deps").mkdir()
            (profile / "deps/libdemo-123.rlib").write_bytes(b"x" * 512 * 1024)
        oldest = self.target / "debug/deps/libdemo-123.rlib"
        os.utime(oldest, (1, 1))
        published = self.target / "debug/demo"
        published.write_bytes(b"published")
        (self.target / "debug/deps/demo-123").hardlink_to(published)
        policy["collect"](self.root, 950 * 1024, free_floor=0)
        self.assertFalse(oldest.exists())
        self.assertTrue((profile / "deps/libdemo-123.rlib").exists())
        self.assertEqual(published.read_bytes(), b"published")

    def test_warm_build_skips_full_scan_until_budget_or_free_space_changes(self):
        self.cargo("ainigma-cache", AINIGMA_DEV_TARGET_LIMIT_GIB="8")
        policy = runpy.run_path(os.environ["AINIGMA_CARGO_POLICY"])
        collect = policy["collect"]
        scans = []
        collect.__globals__["allocated"] = lambda path: scans.append(path) or 0
        collect(self.root, 8 * 1024**3, free_floor=0)
        self.assertEqual(scans, [])
        collect(self.root, 9 * 1024**3, free_floor=0)
        self.assertEqual(scans, [self.root])
        collect(self.root, 9 * 1024**3, free_floor=2**63)
        self.assertEqual(scans, [self.root, self.root])


if __name__ == "__main__":
    unittest.main()
