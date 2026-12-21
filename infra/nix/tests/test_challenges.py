import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_challenges as sync
import range_deploy as deploy
import range_release

BUILDER = "ainigma-artifact-builder.service"


class ChallengeGitTests(unittest.TestCase):
    def setUp(self):
        temporary = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.remote = temporary / "remote"
        self.remote.mkdir()
        self.enterContext(
            patch.dict(
                os.environ,
                {
                    "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": os.devnull,
                    "GIT_ALLOW_PROTOCOL": "file",
                },
            )
        )
        self.git("init", "--initial-branch=main", "--object-format=sha1")
        for key, value in (
            ("user.name", "Challenge Sync Test"),
            ("user.email", "challenges@example.invalid"),
            ("commit.gpgsign", "false"),
        ):
            self.git("config", key, value)

        self.previous = self.commit("Published challenge")
        self.source = temporary / "challenges"
        self.source.mkdir()
        self.repository = self.source / ".git"
        bundle = temporary / "challenges.bundle"
        self.git("bundle", "create", bundle, "refs/heads/main", "--tags")
        self.git("clone", "--bare", "--branch", "main", bundle, self.repository)
        bundle.unlink()
        self.candidate = self.commit("Candidate challenge")

        self.state = temporary / "state"
        self.state.mkdir()
        self.marker = self.state / "maintenance"
        self.enterContext(patch.multiple(deploy, STATE=self.state, MARKER=self.marker))
        self.enterContext(patch.object(sync, "SOURCE", self.source))
        self.enterContext(patch.object(range_release, "REMOTE", str(self.remote)))
        self.enterContext(
            patch.object(range_release, "token", return_value="offline_test")
        )
        self.enterContext(
            patch.object(deploy, "wait_for", side_effect=lambda check, seconds: check())
        )
        self.workers_ready = self.enterContext(
            patch.object(deploy, "workers_ready", return_value=True)
        )

        self.branch = {
            "name": "main",
            "protected": True,
            "commit": {"sha": self.candidate},
        }
        self.workflow = {
            "id": 123,
            "run_attempt": 1,
            "name": "Challenges",
            "path": ".github/workflows/challenges.yml",
            "event": "push",
            "head_branch": "main",
            "head_sha": self.candidate,
            "status": "completed",
            "conclusion": "success",
        }
        self.workflow_runs = [self.workflow]
        self.job = {"name": "verify", "status": "completed", "conclusion": "success"}
        self.github = self.enterContext(
            patch.object(range_release, "github", side_effect=self.api)
        )
        self.idle = True
        self.idle_under_marker = True
        self.revision_reported = self.previous
        self.unhealthy = set()
        self.interrupt_restart_at = None
        self.events = []
        self.probe = self.enterContext(
            patch.object(deploy, "probe", side_effect=self.host_probe)
        )
        self.enterContext(patch.object(sync, "run", side_effect=self.run_command))

    def git(self, *args, repository=None):
        return subprocess.run(
            ["git", "-C", repository or self.remote, *args],
            check=True,
            capture_output=True,
            text=True,
            timeout=10,
        ).stdout.strip()

    def commit(self, label):
        path = self.remote / "example" / "challenge.toml"
        path.parent.mkdir(exist_ok=True)
        path.write_text(f'title = "{label}"\n', encoding="utf-8")
        self.git("add", "--", "example/challenge.toml")
        self.git("commit", "-m", label)
        return self.git("rev-parse", "HEAD")

    def api(self, path):
        request = urlsplit(path)
        if request.path == "/branches/main":
            return self.branch
        if request.path == "/actions/workflows/challenges.yml/runs":
            query = parse_qs(request.query)
            self.assertEqual(query["event"], ["push"])
            self.assertEqual(query["branch"], ["main"])
            self.assertEqual(query["head_sha"], [self.branch["commit"]["sha"]])
            self.assertNotIn("status", query)
            return {
                "total_count": len(self.workflow_runs),
                "workflow_runs": self.workflow_runs,
            }
        if request.path in (
            "/actions/runs/123/attempts/1/jobs",
            "/actions/runs/122/attempts/1/jobs",
        ):
            return {"total_count": 1, "jobs": [self.job]}
        self.fail(f"Unexpected GitHub endpoint {request.path}")

    def head(self):
        return self.git("rev-parse", "HEAD", repository=self.repository)

    def approve(self, revision):
        self.branch["commit"]["sha"] = revision
        self.workflow["head_sha"] = revision

    def host_probe(self, probe):
        if probe == "idle":
            if self.marker.exists():
                self.events.append(("idle with admission closed", self.head()))
                return self.idle_under_marker
            self.events.append(("idle", self.head()))
            return self.idle
        prefix, _, revision = probe.partition(" ")
        self.assertEqual(prefix, "catalog")
        if not self.marker.exists():
            self.assertEqual(revision, self.head())
        else:
            self.events.append((probe, self.head()))
        return revision == self.revision_reported and revision not in self.unhealthy

    def run_command(self, *args, **kwargs):
        self.assertEqual(args, ("systemctl", "restart", BUILDER))
        revision = self.head()
        self.assertTrue(self.marker.exists())
        if self.interrupt_restart_at == revision:
            raise KeyboardInterrupt
        self.events.append(("restart", revision))
        self.revision_reported = revision
        return ""

    def assert_untouched(self):
        self.assertEqual(self.head(), self.previous)
        self.assertFalse(self.marker.exists())
        self.assertFalse(any(event == "restart" for event, _ in self.events))

    def test_green_head_activates_and_keeps_the_published_commit(self):
        sync.main()

        self.assertEqual(self.head(), self.candidate)
        self.assertEqual(
            self.events,
            [
                ("idle", self.previous),
                ("idle with admission closed", self.previous),
                ("restart", self.candidate),
                (f"catalog {self.candidate}", self.candidate),
            ],
        )
        self.assertFalse(self.marker.exists())
        self.assertEqual(list(self.source.iterdir()), [self.repository])
        self.assertEqual(
            self.git(
                "show",
                f"{self.previous}:example/challenge.toml",
                repository=self.repository,
            ),
            'title = "Published challenge"',
        )

        self.events.clear()
        sync.main()
        self.assertEqual(self.events, [])
        self.assertFalse(self.marker.exists())

    def test_unprotected_main_fails_closed(self):
        self.branch["protected"] = False

        with self.assertRaises((ValueError, RuntimeError)):
            sync.main()

        self.assert_untouched()
        self.github.assert_called_once_with("/branches/main")
        self.probe.assert_not_called()

    def test_workflow_requires_the_exact_main_push_and_successful_verify_job(self):
        for report, fields in (
            (self.workflow, {"head_sha": self.previous}),
            (self.workflow, {"head_branch": "topic"}),
            (self.workflow, {"event": "pull_request"}),
            (self.workflow, {"status": "in_progress", "conclusion": None}),
            (self.workflow, {"conclusion": "failure"}),
            (self.job, {"name": "unrelated"}),
            (self.job, {"conclusion": "skipped"}),
        ):
            with self.subTest(fields=fields), patch.dict(report, fields):
                sync.main()
                self.assert_untouched()
                self.probe.assert_not_called()

    def test_busy_host_defers_without_restarting_then_activates_when_idle(self):
        self.idle = False
        sync.main()

        self.assert_untouched()
        self.assertEqual(self.events, [("idle", self.previous)])

        self.idle = True
        sync.main()
        self.assertEqual(self.head(), self.candidate)
        self.assertEqual(self.events.count(("restart", self.candidate)), 1)

    def test_activity_after_initial_idle_probe_defers_activation(self):
        self.idle_under_marker = False
        sync.main()

        self.assert_untouched()
        self.assertEqual(
            self.events,
            [("idle", self.previous), ("idle with admission closed", self.previous)],
        )

    def test_unverifiable_current_catalog_blocks_before_maintenance(self):
        self.revision_reported = None
        with self.assertRaises(RuntimeError):
            sync.main()

        self.assert_untouched()
        self.assertEqual(self.events, [("idle", self.previous)])

    def test_transient_catalog_probe_failure_does_not_reject_a_healthy_commit(self):
        def disconnected_once(probe):
            if probe == f"catalog {self.candidate}":
                self.probe.side_effect = self.host_probe
                raise subprocess.TimeoutExpired("ssh", 30)
            return self.host_probe(probe)

        self.probe.side_effect = disconnected_once
        deploy.wait_for.side_effect = lambda check, seconds: check() or check()
        sync.main()

        self.assertEqual(self.head(), self.candidate)
        self.assertFalse(self.marker.exists())
        self.assertNotIn(("restart", self.previous), self.events)

    def test_interrupted_final_idle_probe_does_not_reject_an_unattempted_sha(self):
        def interrupt_final_probe(probe):
            if probe == "idle" and self.marker.exists():
                raise KeyboardInterrupt
            return self.host_probe(probe)

        self.probe.side_effect = interrupt_final_probe
        with self.assertRaises(KeyboardInterrupt):
            sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertTrue(self.marker.exists())
        self.assertEqual(self.events, [("idle", self.previous)])

        self.events.clear()
        self.github.reset_mock()
        self.probe.side_effect = self.host_probe
        sync.main()

        self.assertEqual(self.events, [])
        self.assert_untouched()
        self.github.assert_not_called()

        sync.main()
        self.assertEqual(self.head(), self.candidate)

    def test_ref_lock_does_not_restart_the_builder_or_quarantine_the_commit(self):
        lock = self.repository / "HEAD.lock"
        lock.touch()
        with self.assertRaises(subprocess.CalledProcessError):
            sync.main()
        self.assert_untouched()

        lock.unlink()
        sync.main()
        self.assertEqual(self.head(), self.candidate)

    def test_system_deployment_keeps_ownership_of_its_maintenance_marker(self):
        marker = json.dumps({"phase": "switching"})
        self.marker.write_text(marker, encoding="utf-8")

        sync.main()

        self.assertEqual(self.marker.read_text(), marker)
        self.assertEqual(self.head(), self.previous)
        self.assertEqual(self.events, [])
        self.github.assert_not_called()

    def test_symlinked_git_repository_is_rejected_before_fetching(self):
        actual_repository = self.source / "repository.git"
        self.repository.rename(actual_repository)
        self.repository.symlink_to(actual_repository, target_is_directory=True)

        with self.assertRaises(ValueError):
            sync.main()

        self.assert_untouched()
        self.github.assert_not_called()
        self.probe.assert_not_called()

    def test_newest_pending_run_blocks_an_earlier_success(self):
        self.workflow_runs.append(dict(self.workflow, id=122))
        self.workflow.update(status="in_progress", conclusion=None)

        sync.main()

        self.assert_untouched()
        self.probe.assert_not_called()

    def test_unapproved_tip_that_moves_between_lookup_and_fetch_is_never_activated(
        self,
    ):
        latest = self.commit("New main tip without approval")

        with self.assertRaises((ValueError, RuntimeError)):
            sync.main()

        self.assert_untouched()

        self.approve(latest)
        sync.main()
        self.assertEqual(self.head(), latest)

    def test_main_moving_after_fetch_defers_activation(self):
        def move_main(probe):
            if probe == "idle" and not self.marker.exists():
                self.branch["commit"]["sha"] = self.commit("New main tip after fetch")
            return self.host_probe(probe)

        self.probe.side_effect = move_main
        sync.main()

        self.assert_untouched()
        self.assertEqual(self.events, [("idle", self.previous)])

    def test_rerun_during_fetch_invalidates_the_first_approval(self):
        def rerun(probe):
            self.workflow.update(run_attempt=2, status="in_progress", conclusion=None)
            return self.host_probe(probe)

        self.probe.side_effect = rerun
        sync.main()

        self.assert_untouched()
        self.assertEqual(self.events, [("idle", self.previous)])

    def test_rewritten_main_cannot_replace_the_active_commit(self):
        sync.main()
        self.events.clear()
        self.git("reset", "--hard", self.previous)
        self.approve(self.commit("Divergent challenge"))

        with self.assertRaises(
            (ValueError, RuntimeError, subprocess.CalledProcessError)
        ):
            sync.main()

        self.assertEqual(self.head(), self.candidate)
        self.assertFalse(self.marker.exists())
        self.assertFalse(any(event == "restart" for event, _ in self.events))

    def test_missing_candidate_inventory_rolls_back_once_and_skips_failed_sha(self):
        self.unhealthy.add(self.candidate)

        with self.assertRaises(RuntimeError):
            sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertEqual(
            self.events,
            [
                ("idle", self.previous),
                ("idle with admission closed", self.previous),
                ("restart", self.candidate),
                (f"catalog {self.candidate}", self.candidate),
                ("idle with admission closed", self.candidate),
                ("restart", self.previous),
                (f"catalog {self.previous}", self.previous),
            ],
        )
        self.assertFalse(self.marker.exists())

        self.events.clear()
        sync.main()
        self.assertEqual(self.head(), self.previous)
        self.assertEqual(self.events, [])

        next_candidate = self.commit("New candidate after rollback")
        self.approve(next_candidate)
        sync.main()
        self.assertEqual(self.head(), next_candidate)

    def test_rollback_holds_admission_closed_until_the_builder_is_ready(self):
        self.unhealthy.add(self.candidate)
        self.workers_ready.return_value = False

        with self.assertRaises(RuntimeError):
            sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertTrue(self.marker.exists())
        self.assertEqual(self.revision_reported, self.previous)

        self.workers_ready.return_value = True
        sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertIn((f"catalog {self.previous}", self.previous), self.events)
        self.assertEqual(self.events.count(("restart", self.previous)), 1)
        self.workers_ready.assert_called_with((BUILDER,))
        self.assertFalse(self.marker.exists())

    def test_interrupted_rollback_restarts_builder_even_with_old_head(self):
        self.unhealthy.add(self.candidate)
        self.interrupt_restart_at = self.previous
        with self.assertRaises(KeyboardInterrupt):
            sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertEqual(self.revision_reported, self.candidate)
        self.assertTrue(self.marker.exists())

        self.interrupt_restart_at = None
        sync.main()
        self.assertEqual(self.revision_reported, self.previous)
        self.assertEqual(self.events.count(("restart", self.previous)), 1)
        self.assertFalse(self.marker.exists())

    def test_interruption_after_head_change_recovers_even_if_github_is_unavailable(
        self,
    ):
        self.interrupt_restart_at = self.candidate
        with self.assertRaises(KeyboardInterrupt):
            sync.main()

        self.assertEqual(self.head(), self.candidate)
        marker = json.loads(self.marker.read_text())
        self.assertEqual(marker["previous"], self.previous)
        self.assertEqual(marker["sha"], self.candidate)

        self.interrupt_restart_at = None
        self.github.reset_mock()
        self.github.side_effect = OSError("GitHub unavailable")
        with patch.object(range_release, "token", side_effect=FileNotFoundError):
            sync.main()

        self.assertEqual(self.head(), self.previous)
        self.assertIn(("restart", self.previous), self.events)
        self.assertIn((f"catalog {self.previous}", self.previous), self.events)
        self.assertFalse(self.marker.exists())
        self.github.assert_not_called()


if __name__ == "__main__":
    unittest.main()
