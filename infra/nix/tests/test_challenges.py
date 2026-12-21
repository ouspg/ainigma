import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import ANY, Mock, patch

from release_fixtures import GitHubRelease, commit, git, init_repository

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_challenges as sync
import range_deploy as deploy
import range_release

CATALOG = "example/challenge.toml"


class ChallengeGitTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.remote, self.repo = root / "remote", root / "challenges/.git"
        init_repository(self.remote, "main")
        self.previous = self.commit("Published challenge")
        git(self.remote, "clone", "--bare", self.remote.as_uri(), self.repo)
        self.candidate = self.commit("Candidate challenge")

        self.marker = root / "maintenance"
        self.restart = Mock()
        self.probe = Mock(return_value=True)
        self.release = GitHubRelease("main", self.candidate, "challenges.yml", "verify")
        self.github = Mock(side_effect=self.release)
        self.enterContext(patch.dict(os.environ, GIT_ALLOW_PROTOCOL="file"))
        self.enterContext(patch.multiple(sync, REPO=self.repo, run=self.restart))
        self.enterContext(
            patch.multiple(
                range_release,
                REMOTE=self.remote.as_uri(),
                github=self.github,
                token=lambda: "offline_test",
            )
        )
        self.enterContext(
            patch.multiple(
                deploy,
                STATE=root,
                MARKER=self.marker,
                probe=self.probe,
                workers_ready=lambda _: True,
                wait_for=lambda ready, _: ready(),
            )
        )

    def commit(self, title):
        return commit(self.remote, title, CATALOG, f'title = "{title}"\n')

    def assert_catalog(self, revision, *, closed=False):
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), revision)
        self.assertEqual(self.marker.exists(), closed)

    def assert_unchanged(self):
        self.assert_catalog(self.previous)
        self.restart.assert_not_called()

    def recover_offline(self):
        with patch.multiple(range_release, github=self.fail, token=self.fail):
            sync.main()
        self.assert_catalog(self.previous)

    def test_verified_catalog_activates_once_and_keeps_old_content(self):
        def verify(request):
            if request == f"catalog {self.candidate}":
                self.assert_catalog(self.candidate, closed=True)
            return True

        self.probe.side_effect = verify
        sync.main()
        sync.main()

        self.assert_catalog(self.candidate)
        self.probe.assert_any_call(f"catalog {self.candidate}")
        self.restart.assert_called_once_with(
            "systemctl", "restart", "ainigma-artifact-builder.service", timeout=ANY
        )
        self.assertEqual(list(self.repo.parent.iterdir()), [self.repo])
        self.assertEqual(
            git(self.repo, "show", f"{self.previous}:{CATALOG}"),
            'title = "Published challenge"',
        )

    def test_unprotected_branch_and_unapproved_commit_cannot_activate(self):
        with (
            patch.dict(self.release.branch, protected=False),
            self.assertRaises(ValueError),
        ):
            sync.main()
        self.assert_unchanged()

        with patch.dict(self.release.jobs[0], conclusion="skipped"):
            sync.main()
        self.assert_unchanged()
        self.probe.assert_not_called()

    def test_busy_host_defers_before_and_after_closing_admission(self):
        self.probe.return_value = False
        sync.main()
        self.assert_unchanged()

        self.probe.side_effect = lambda _: not self.marker.exists()
        sync.main()
        self.assert_unchanged()

    def test_unverifiable_current_catalog_blocks_activation(self):
        self.probe.side_effect = lambda request: request != f"catalog {self.previous}"
        with self.assertRaises(RuntimeError):
            sync.main()
        self.assert_unchanged()

    def test_interruption_before_switch_leaves_candidate_eligible(self):
        def interrupt_when_closed(_):
            if self.marker.exists():
                raise KeyboardInterrupt
            return True

        with (
            patch.object(deploy, "probe", interrupt_when_closed),
            self.assertRaises(KeyboardInterrupt),
        ):
            sync.main()
        self.assert_catalog(self.previous, closed=True)
        self.recover_offline()
        self.restart.assert_not_called()

        sync.main()
        self.assert_catalog(self.candidate)

    def test_failed_ref_update_leaves_candidate_eligible(self):
        lock = self.repo / "HEAD.lock"
        lock.touch()
        with self.assertRaises(subprocess.CalledProcessError):
            sync.main()
        self.assert_unchanged()

        lock.unlink()
        sync.main()
        self.assert_catalog(self.candidate)

    def test_system_deployment_keeps_its_maintenance_marker(self):
        marker = '{"phase": "switching"}'
        self.marker.write_text(marker)
        sync.main()

        self.assert_catalog(self.previous, closed=True)
        self.assertEqual(self.marker.read_text(), marker)
        self.github.assert_not_called()
        self.restart.assert_not_called()

    def test_symlinked_repository_is_rejected_before_fetching(self):
        actual = self.repo.rename(self.repo.parent / "repository.git")
        self.repo.symlink_to(actual, target_is_directory=True)
        with self.assertRaises(ValueError):
            sync.main()
        self.assert_unchanged()
        self.github.assert_not_called()

    def test_fetch_cannot_activate_an_unapproved_tip(self):
        latest = self.commit("Tip moved before fetch")
        with self.assertRaises(ValueError):
            sync.main()
        self.assert_unchanged()

        self.release.approve(latest)
        sync.main()
        self.assert_catalog(latest)

    def test_local_checkout_change_during_update_leaves_admission_open(self):
        git(self.remote, "switch", "-c", "manual")
        manual = self.commit("Manual update")
        git(self.repo, "fetch", self.remote.as_uri(), "manual")

        def move_checkout(path):
            self.github.side_effect = self.release
            git(self.repo, "update-ref", "HEAD", manual, self.previous)
            return self.release(path)

        self.github.side_effect = move_checkout
        with self.assertRaises(RuntimeError):
            sync.main()
        self.assert_catalog(manual)
        self.restart.assert_not_called()

    def test_rechecks_branch_and_approval_before_activation(self):
        for response, changes in (
            (self.release.branch, {"commit": {"sha": self.previous}}),
            (self.release.run, {"status": "in_progress", "conclusion": None}),
        ):

            def supersede(_, response=response, changes=changes):
                response.update(changes)
                return True

            with (
                self.subTest(changes=changes),
                patch.dict(response),
                patch.object(deploy, "probe", supersede),
            ):
                sync.main()
                self.assert_unchanged()

    def test_rewritten_history_cannot_replace_the_active_commit(self):
        # On the first fetch there is no candidate ref for Git to protect.
        git(self.remote, "switch", "--orphan", "rewritten")
        self.release.approve(self.commit("Divergent challenge"))
        git(self.remote, "branch", "-M", "main")

        with self.assertRaises((ValueError, subprocess.CalledProcessError)):
            sync.main()
        self.assert_unchanged()

    def test_rollback_waits_for_readiness_and_rejects_failed_revision(self):
        self.probe.side_effect = lambda request: request != f"catalog {self.candidate}"
        with (
            patch.object(deploy, "workers_ready", return_value=False),
            self.assertRaises(RuntimeError),
        ):
            sync.main()
        self.assert_catalog(self.previous, closed=True)
        self.assertEqual(self.restart.call_count, 2)

        self.restart.reset_mock()
        self.recover_offline()
        sync.main()
        self.assert_unchanged()

        latest = self.commit("Healthy release after rollback")
        self.release.approve(latest)
        sync.main()
        self.assert_catalog(latest)

    def test_interrupted_activation_and_rollback_recover_offline(self):
        self.restart.side_effect = KeyboardInterrupt
        with self.assertRaises(KeyboardInterrupt):
            sync.main()
        self.assert_catalog(self.candidate, closed=True)

        with self.assertRaises(KeyboardInterrupt):
            self.recover_offline()
        self.assert_catalog(self.previous, closed=True)

        self.restart.reset_mock(side_effect=True)
        self.recover_offline()
        self.restart.assert_called_once()


if __name__ == "__main__":
    unittest.main()
