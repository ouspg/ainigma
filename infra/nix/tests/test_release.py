import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from http.client import BadStatusLine
from io import BytesIO
from pathlib import Path
from unittest.mock import Mock, patch

from release_fixtures import GitHubRelease, commit, git, init_repository

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_release

SHA = "a" * 40


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.release = GitHubRelease("range", SHA, "rust.yml", "build", "promote-signed")
        self.enterContext(patch.object(range_release, "github", self.release))

    def test_selects_only_a_valid_protected_branch_tip(self):
        self.assertEqual(range_release.release(), SHA)
        for fields in (
            {"protected": False},
            {"protected": "true"},
            {"name": "other"},
            {"commit": {}},
            {"commit": {"sha": "a" * 39}},
            {"commit": {"sha": "A" * 40}},
            {"commit": {"sha": "g" * 40}},
        ):
            with (
                self.subTest(fields=fields),
                patch.dict(self.release.branch, fields),
                self.assertRaises((KeyError, ValueError)),
            ):
                range_release.release()

    def test_approval_requires_the_exact_push_and_successful_jobs(self):
        self.assertEqual(range_release.approved_run(SHA), (123, 2))
        self.assertIs(range_release.approved(SHA), True)
        run = self.release.run
        build, promotion = self.release.jobs
        for record, changes in (
            (run, {"id": True}),
            (run, {"run_attempt": 0}),
            (run, {"path": ".github/workflows/other.yml"}),
            (run, {"head_branch": "other"}),
            (run, {"head_sha": "b" * 40}),
            (run, {"event": "pull_request"}),
            (run, {"conclusion": "failure"}),
            (build, {"conclusion": "skipped"}),
            (promotion, {"name": "unrelated"}),
            (promotion, {"conclusion": "failure"}),
            (promotion, {"status": "in_progress", "conclusion": None}),
        ):
            with self.subTest(changes=changes), patch.dict(record, changes):
                self.assertIsNone(range_release.approved_run(SHA))
                self.assertIs(range_release.approved(SHA), False)

    def test_approval_requires_a_successful_latest_run(self):
        self.release.runs.insert(
            0, dict(self.release.run, id=124, status="in_progress", conclusion=None)
        )
        self.assertFalse(range_release.approved(SHA))

        self.release.runs.clear()
        self.assertFalse(range_release.approved(SHA))


class CacheTests(unittest.TestCase):
    host = "productionresultssa0.blob.core.windows.net"
    target = "/actions-results/cache.zip?sig=secret"
    location = f"https://{host}{target}"
    content = b"verified archive"

    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.destination = directory / "cache.zip"
        self.release = GitHubRelease("range", SHA, "rust.yml", "build", "promote-signed")
        self.artifact = {
            "id": 456,
            "name": f"range-cache-{SHA}-2",
            "expired": False,
            "size_in_bytes": len(self.content),
            "digest": "sha256:" + hashlib.sha256(self.content).hexdigest(),
        }
        self.listing = {"total_count": 1, "artifacts": [self.artifact]}
        self.release.responses["/actions/runs/123/artifacts"] = self.listing
        self.enterContext(patch.object(range_release, "github", self.release))
        self.enterContext(
            patch.object(range_release, "token", return_value="test_only")
        )
        self.connect = self.enterContext(patch.object(range_release, "HTTPSConnection"))
        self.api, self.blob = Mock(), Mock()

    def download(self, *, redirect=location, body=content, status=200):
        self.connect.side_effect = [self.api, self.blob]
        response = self.api.getresponse.return_value = BytesIO()
        response.status = 302
        response.getheader = {"Location": redirect}.get
        response = self.blob.getresponse.return_value = BytesIO(body)
        response.status = status
        range_release.download_cache(SHA, self.destination)

    def test_only_the_github_api_receives_the_token(self):
        self.download()
        self.assertEqual(self.destination.read_bytes(), self.content)
        self.assertEqual(
            [call.args[0] for call in self.connect.call_args_list],
            ["api.github.com", self.host],
        )
        request = self.api.request.call_args
        self.assertEqual(
            request.args,
            ("GET", f"/repos/{range_release.REPO}/actions/artifacts/456/zip"),
        )
        self.assertEqual(request.kwargs["headers"]["Authorization"], "Bearer test_only")
        self.blob.request.assert_called_once_with("GET", self.target)

    def test_requires_one_live_artifact_from_the_approved_attempt(self):
        for record, changes in (
            (self.release.run, {"conclusion": "failure"}),
            (self.release.jobs[1], {"status": "in_progress"}),
            (self.listing, {"total_count": 0, "artifacts": []}),
            (self.listing, {"total_count": 2, "artifacts": [self.artifact] * 2}),
            (self.artifact, {"workflow_run": {"id": 124, "head_sha": SHA}}),
            (self.artifact, {"workflow_run": {"id": 123, "head_sha": "b" * 40}}),
            (self.artifact, {"name": f"range-cache-{SHA}-1"}),
            (self.artifact, {"expired": True}),
            (self.artifact, {"id": "../other"}),
            (self.artifact, {"size_in_bytes": True}),
            (self.artifact, {"size_in_bytes": 1024**3 + 1}),
            (self.artifact, {"digest": None}),
            (self.artifact, {"digest": "sha1:" + "0" * 40}),
        ):
            with self.subTest(changes=changes), patch.dict(record, changes):
                with self.assertRaises(ValueError):
                    self.download()
                self.connect.assert_not_called()

    def test_rejects_non_github_or_insecure_redirects_without_disclosing_urls(self):
        for prefix in (
            f"http://{self.host}",
            f"https://{self.host}.example.org",
            f"https://{self.host}@example.org",
            f"https://{self.host}:8443",
            "https://other.blob.core.windows.net",
        ):
            with self.subTest(prefix=prefix), self.assertRaises(ValueError) as error:
                self.download(redirect=prefix + self.target)
            self.assertNotIn("secret", str(error.exception))
            self.blob.request.assert_not_called()

    def test_rejects_another_redirect_or_corrupt_archive_before_replacement(self):
        self.destination.write_bytes(b"previous")
        for options in (
            {"status": 302},
            {"body": self.content[:-1]},
            {"body": self.content + b"!"},
            {"body": b"!" * len(self.content)},
        ):
            with (
                self.subTest(options=options),
                self.assertRaises((ValueError, OSError)),
            ):
                self.download(**options)
            self.assertEqual(self.destination.read_bytes(), b"previous")

    def test_http_protocol_errors_do_not_disclose_signed_urls(self):
        self.blob.getresponse.side_effect = BadStatusLine(self.location)
        with self.assertRaises(OSError) as error:
            self.download()
        self.assertNotIn("secret", str(error.exception))


class GitCredentialsTests(unittest.TestCase):
    remote = "https://example.invalid/private-catalog.git"

    def setUp(self):
        self.enterContext(
            patch.multiple(
                range_release, REPO=range_release.PUBLIC_REPO, REMOTE=self.remote
            )
        )
        self.enterContext(patch.dict(os.environ, clear=True))

    def test_public_fetch_ignores_ambient_git_credentials_and_tracing(self):
        os.environ.update(GIT_TRACE_CURL="1", GIT_CONFIG_COUNT="2")
        env = range_release.git_environment(authenticate=True)

        self.assertNotIn("GIT_CONFIG_COUNT", env)
        self.assertNotIn("GIT_TRACE_CURL", env)
        self.assertEqual(env["GIT_TERMINAL_PROMPT"], "0")

    def test_public_platform_cache_requires_its_own_credential(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        os.environ.update(CREDENTIALS_DIRECTORY=directory, RANGE_CACHE_ENABLED="1")
        with self.assertRaises(FileNotFoundError):
            range_release.token()
        Path(directory, "github").write_text("platform_only")
        self.assertEqual(range_release.token(), "platform_only")
        self.assertNotIn(
            "GIT_CONFIG_COUNT", range_release.git_environment(authenticate=True)
        )
        os.environ["RANGE_CACHE_ENABLED"] = "0"
        self.assertIsNone(range_release.token())

    def test_private_fetch_requires_its_own_remote_scoped_credential(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        os.environ.update(
            CREDENTIALS_DIRECTORY=directory, RANGE_CHALLENGE_ROOT="/private"
        )
        credential = Path(directory, "github")
        with self.assertRaises(FileNotFoundError):
            range_release.git_environment(authenticate=True)
        credential.write_text("test\nextra-header")
        with self.assertRaises(ValueError):
            range_release.git_environment(authenticate=True)
        credential.write_text("test_only")
        self.assertNotIn("GIT_CONFIG_COUNT", range_release.git_environment())
        env = range_release.git_environment(authenticate=True)

        self.assertEqual(env["GIT_CONFIG_KEY_0"], f"http.{self.remote}.extraHeader")
        self.assertNotIn("CREDENTIALS_DIRECTORY", env)


class FetchTests(unittest.TestCase):
    def setUp(self):
        temp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.remote, self.source = temp / "remote", temp / "source.git"
        init_repository(self.remote, "range")
        self.enterContext(patch.dict(os.environ, GIT_ALLOW_PROTOCOL="file"))
        os.environ.pop("RANGE_CHALLENGE_ROOT", None)
        self.enterContext(
            patch.multiple(
                range_release,
                SOURCE=self.source,
                REMOTE=self.remote.as_uri(),
                REPO=range_release.PUBLIC_REPO,
            )
        )

    def fetched_tip(self):
        return git(self.source, "rev-parse", "refs/heads/range")

    def test_selects_by_first_parent_not_completion_order_or_merged_history(self):
        old = commit(self.remote, "Old")
        floor = commit(self.remote, "Deployed")
        git(self.remote, "switch", "-c", "side")
        side = commit(self.remote, "Side", path="side.txt")
        git(self.remote, "switch", "range")
        first = commit(self.remote, "First")
        second = commit(self.remote, "Second")
        git(self.remote, "merge", "--no-edit", "side")
        tip = commit(self.remote, "Pending")
        range_release.fetch(tip)
        runs = [
            {"head_sha": sha, "status": "completed", "conclusion": "success"}
            for sha in (side, old, first, second)
        ]
        with patch.object(range_release, "github", return_value={"workflow_runs": runs}):
            self.assertEqual(range_release.ancestor_candidates(tip, floor), [second, first, floor])
            runs.insert(0, {"head_sha": second, "status": "queued"})
            self.assertEqual(range_release.ancestor_candidates(tip, floor), [first, floor])
            self.assertEqual(range_release.ancestor_candidates(tip, second), [second])
            self.assertEqual(range_release.ancestor_candidates(tip, side), [])
        newer = commit(self.remote, "Next push")
        self.assertTrue(range_release.on_branch(second, newer))
        self.assertFalse(range_release.on_branch(side, newer))

    def test_release_resolves_the_real_host_and_build_inputs(self):
        # Give detached or shallow CI checkouts a local range tip with the same tree.
        checkout = Path(__file__).resolve().parents[3]
        git(self.remote, "fetch", "--depth=1", "--no-tags", checkout.as_uri(), "HEAD")
        revision = git(self.remote, "commit-tree", "FETCH_HEAD^{tree}", "-m", "Release")
        git(self.remote, "update-ref", "HEAD", revision)

        range_release.fetch(revision)
        self.assertEqual(set(range_release.evaluate(revision)), {"system", "inputs"})

    def test_fetch_allows_retries_but_rejects_moved_and_rewound_tips(self):
        first = commit(self.remote, "First release")
        range_release.fetch(first)
        self.assertEqual(self.fetched_tip(), first)

        second = commit(self.remote, "Second release")
        with self.assertRaises(ValueError):
            range_release.fetch(first)
        range_release.fetch(second)
        range_release.fetch(second)
        self.assertEqual(self.fetched_tip(), second)

        git(self.remote, "reset", "--hard", first)
        with self.assertRaises((ValueError, subprocess.CalledProcessError)):
            range_release.fetch(first)
        self.assertEqual(self.fetched_tip(), second)


def derivation(out, *, path=None, system="x86_64-linux"):
    return {
        "system": system,
        "outputs": {"out": {"path": path or out}},
        "env": {"out": out},
    }


class DerivationTests(unittest.TestCase):
    system = (
        "/nix/store/" + "1" * 32 + "-nixos-system-ainigma-range-test.drv",
        "/nix/store/" + "2" * 32 + "-nixos-system-ainigma-range-test",
    )
    inputs = (
        "/nix/store/" + "3" * 32 + "-range-build-inputs.drv",
        "/nix/store/" + "4" * 32 + "-range-build-inputs",
    )

    def test_selects_release_inputs_only_for_cache_enabled_deployment(self):
        outputs = {drv: derivation(out) for drv, out in (self.system, self.inputs)}
        for enabled, expected in (
            ("0", "range-build-inputs"),
            ("1", "range-release-inputs"),
        ):
            with (
                self.subTest(enabled=enabled),
                patch.dict(os.environ, RANGE_CACHE_ENABLED=enabled),
                patch.object(
                    range_release, "run", return_value=json.dumps(outputs)
                ) as run,
            ):
                self.assertEqual(range_release.evaluate(SHA)["inputs"], self.inputs)
                self.assertTrue(run.call_args.args[-1].endswith(f"#{expected}"))

    def test_reads_both_nix_derivation_formats(self):
        expected = {"system": self.system, "inputs": self.inputs}
        absolute = {drv: derivation(out) for drv, out in expected.values()}
        relative = {
            Path(drv).name: derivation(out, path=Path(out).name)
            for drv, out in expected.values()
        }
        self.assertEqual(range_release.derivations(absolute), expected)
        wrapped = {"version": 4, "derivations": relative}
        self.assertEqual(range_release.derivations(wrapped), expected)

    def test_rejects_incomplete_ambiguous_or_untrusted_nix_outputs(self):
        system_drv, system_out = self.system
        drv, out = self.inputs
        duplicate = "/nix/store/" + "5" * 32 + "-range-build-inputs.drv"
        for inputs in (
            {},
            {drv: derivation(out), duplicate: derivation(out)},
            {"/tmp/inputs.drv": derivation(out)},
            {out: derivation(out)},
            {drv: derivation(out, system="aarch64-linux")},
            {drv: derivation(out, path=system_out)},
            {drv: derivation(out + "-unexpected")},
            {drv: derivation("/tmp/" + Path(out).name)},
            {drv: derivation(out + "/../escape")},
        ):
            with self.subTest(inputs=inputs), self.assertRaises(ValueError):
                range_release.derivations(
                    {system_drv: derivation(system_out), **inputs}
                )


if __name__ == "__main__":
    unittest.main()
