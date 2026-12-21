import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_release

SHA = "a" * 40
OTHER_SHA = "b" * 40


class ReleaseTests(unittest.TestCase):
    def test_public_fetch_drops_ambient_credentials_and_tracing(self):
        with (
            patch.object(range_release, "REPO", "ouspg/ainigma"),
            patch.dict(
                os.environ, {"GIT_TRACE_CURL": "1", "GIT_CONFIG_COUNT": "2"}, clear=True
            ),
        ):
            env = range_release.git_environment(authenticate=True)
            self.assertNotIn("GIT_CONFIG_COUNT", env)
            self.assertNotIn("GIT_TRACE_CURL", env)
            self.assertEqual(env["GIT_TERMINAL_PROMPT"], "0")

    def test_private_catalog_requires_its_own_credential(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            patch.dict(
                os.environ,
                {
                    "CREDENTIALS_DIRECTORY": directory,
                    "RANGE_CHALLENGE_ROOT": "/private",
                },
            ),
        ):
            local = range_release.git_environment()
            self.assertNotIn("GIT_CONFIG_COUNT", local)
            with self.assertRaises(FileNotFoundError):
                range_release.git_environment(authenticate=True)
            Path(directory, "github").write_text("test_only")
            env = range_release.git_environment(authenticate=True)
            self.assertEqual(
                env["GIT_CONFIG_KEY_0"], f"http.{range_release.REMOTE}.extraHeader"
            )
            self.assertNotIn("CREDENTIALS_DIRECTORY", env)

    def test_reads_protected_release_tip(self):
        response = {
            "name": "range",
            "protected": True,
            "commit": {"sha": SHA},
        }
        with patch.object(range_release, "github", return_value=response) as github:
            self.assertEqual(range_release.release(), SHA)
        github.assert_called_once_with("/branches/range")

    def test_rejects_unprotected_or_invalid_release_tip(self):
        for fields in (
            {"protected": False},
            {"protected": "true"},
            {"name": "main"},
            {"commit": {"sha": "a" * 39}},
            {"commit": {"sha": "A" * 40}},
            {"commit": {"sha": "g" * 40}},
        ):
            response = {
                "name": "range",
                "protected": True,
                "commit": {"sha": SHA},
            }
            response.update(fields)
            with (
                self.subTest(fields=fields),
                patch.object(range_release, "github", return_value=response),
                self.assertRaises(ValueError),
            ):
                range_release.release()

    def test_release_missing_commit_fails_closed(self):
        response = {"name": "range", "protected": True, "commit": {}}
        with (
            patch.object(range_release, "github", return_value=response),
            self.assertRaises((ValueError, KeyError)),
        ):
            range_release.release()

    def check_approval(self, run_fields=None, job_fields=None, build="success"):
        run = {
            "id": 123,
            "run_attempt": 1,
            "name": "Rust",
            "path": ".github/workflows/rust.yml",
            "head_branch": "range",
            "head_sha": SHA,
            "event": "push",
            "status": "completed",
            "conclusion": "success",
        }
        if run_fields:
            run.update(run_fields)
        job = {"name": "promote", "status": "completed", "conclusion": "success"}
        if job_fields:
            job.update(job_fields)

        def github(path):
            endpoint = urlsplit(path).path
            if endpoint == "/actions/workflows/rust.yml/runs":
                return {"total_count": 1, "workflow_runs": [run]}
            if endpoint in (
                "/actions/runs/123/jobs",
                "/actions/runs/123/attempts/1/jobs",
            ):
                result = {"name": "build", "status": "completed", "conclusion": build}
                return {"total_count": 2, "jobs": [result, job]}
            self.fail(f"Unexpected GitHub endpoint: {endpoint}")

        with patch.object(range_release, "github", side_effect=github):
            return range_release.approved(SHA)

    def test_approval_requires_promotion_of_exact_commit(self):
        self.assertTrue(self.check_approval())
        self.assertFalse(self.check_approval(build="skipped"))
        for fields in (
            {"path": ".github/workflows/other.yml"},
            {"head_sha": OTHER_SHA},
            {"head_branch": "main"},
            {"event": "pull_request"},
            {"conclusion": "failure"},
            {"conclusion": None, "status": "in_progress"},
        ):
            with self.subTest(run=fields):
                self.assertFalse(self.check_approval(run_fields=fields))
        for fields in (
            {"name": "build"},
            {"conclusion": "skipped"},
            {"conclusion": "failure"},
            {"conclusion": None, "status": "in_progress"},
        ):
            with self.subTest(job=fields):
                self.assertFalse(self.check_approval(job_fields=fields))

    def test_release_without_workflow_runs_is_not_approved(self):
        with patch.object(
            range_release,
            "github",
            return_value={"total_count": 0, "workflow_runs": []},
        ):
            self.assertFalse(range_release.approved(SHA))


class FetchTests(unittest.TestCase):
    def setUp(self):
        temp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.remote = temp / "remote"
        self.source = temp / "source.git"
        self.remote.mkdir()
        self.enterContext(
            patch.dict(
                os.environ,
                {
                    "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": os.devnull,
                },
            )
        )
        self.git("init", "--initial-branch=range")
        for name, value in (
            ("user.name", "Release Test"),
            ("user.email", "release@example.invalid"),
            ("commit.gpgsign", "false"),
        ):
            self.git("config", name, value)
        self.enterContext(
            patch.multiple(
                range_release, SOURCE=self.source, REMOTE=self.remote.as_uri()
            )
        )
        self.enterContext(
            patch.object(range_release, "token", return_value="offline_test")
        )

    def git(self, *args, repository=None):
        return subprocess.run(
            ["git", "-C", str(repository or self.remote), *args],
            check=True,
            capture_output=True,
            text=True,
            timeout=10,
        ).stdout.strip()

    def commit(self, contents):
        (self.remote / "release.txt").write_text(contents, encoding="utf-8")
        self.git("add", "release.txt")
        self.git("commit", "-m", contents)
        return self.git("rev-parse", "HEAD")

    def fetched_tip(self):
        return self.git("rev-parse", "refs/heads/range", repository=self.source)

    def test_fetch_accepts_initial_release_and_fast_forward_retries(self):
        first = self.commit("First release")
        range_release.fetch(first)
        range_release.fetch(first)
        self.assertEqual(self.fetched_tip(), first)

        second = self.commit("Second release")
        range_release.fetch(second)
        range_release.fetch(second)
        self.assertEqual(self.fetched_tip(), second)

    def test_fetch_rejects_branch_moving_after_release_lookup(self):
        first = self.commit("First release")
        range_release.fetch(first)
        second = self.commit("Second release")

        with self.assertRaises(ValueError):
            range_release.fetch(first)

        range_release.fetch(second)
        self.assertEqual(self.fetched_tip(), second)

    def test_fetch_rejects_rewound_release(self):
        first = self.commit("First release")
        range_release.fetch(first)
        second = self.commit("Second release")
        range_release.fetch(second)

        self.git("reset", "--hard", first)
        with self.assertRaises((ValueError, subprocess.CalledProcessError)):
            range_release.fetch(first)
        self.assertEqual(self.fetched_tip(), second)

        self.git("reset", "--hard", second)
        range_release.fetch(second)
        self.assertEqual(self.fetched_tip(), second)


class DerivationTests(unittest.TestCase):
    system_drv = "/nix/store/" + "1" * 32 + "-nixos-system-ainigma-range-26.05.drv"
    system_out = "/nix/store/" + "2" * 32 + "-nixos-system-ainigma-range-26.05"
    inputs_drv = "/nix/store/" + "3" * 32 + "-range-build-inputs.drv"
    inputs_out = "/nix/store/" + "4" * 32 + "-range-build-inputs"

    def document(self, relative=False):
        def entry(drv, out):
            return (Path(drv).name if relative else drv), {
                "system": "x86_64-linux",
                "outputs": {"out": {"path": Path(out).name if relative else out}},
                "env": {"out": out},
            }

        result = dict(
            [
                entry(self.system_drv, self.system_out),
                entry(self.inputs_drv, self.inputs_out),
            ]
        )
        return {"version": 4, "derivations": result} if relative else result

    def test_recognizes_old_and_new_nix_derivation_json(self):
        expected = {
            "system": (self.system_drv, self.system_out),
            "inputs": (self.inputs_drv, self.inputs_out),
        }
        for relative in (False, True):
            with self.subTest(relative=relative):
                self.assertEqual(
                    range_release.derivations(self.document(relative)), expected
                )

    def test_rejects_incomplete_or_duplicate_outputs(self):
        document = self.document()
        del document[self.inputs_drv]
        with self.assertRaises(ValueError):
            range_release.derivations(document)

        document = self.document()
        duplicate = "/nix/store/" + "5" * 32 + "-range-build-inputs.drv"
        document[duplicate] = document[self.inputs_drv]
        with self.assertRaises(ValueError):
            range_release.derivations(document)

    def test_rejects_unexpected_derivations(self):
        for field in (
            {"system": "aarch64-linux"},
            {"env": {"out": self.system_out}},
            {"outputs": {"out": {"path": "/tmp/range-build-inputs"}}},
            {"outputs": {"out": {"path": self.inputs_out + "/../escape"}}},
        ):
            document = self.document()
            document[self.inputs_drv].update(field)
            with self.subTest(field=field), self.assertRaises(ValueError):
                range_release.derivations(document)

        for path in ("/tmp/range-build-inputs.drv", self.inputs_out):
            document = self.document()
            document[path] = document.pop(self.inputs_drv)
            with self.subTest(path=path), self.assertRaises(ValueError):
                range_release.derivations(document)


if __name__ == "__main__":
    unittest.main()
