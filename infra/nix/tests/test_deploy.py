import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_deploy as deploy
import range_migrate

SHA = "a" * 40
EARLIER, INITIAL, ADDITION, LATER = (
    f"200001{day:02}000000_migration.sql" for day in range(1, 5)
)
INSTALLED = {INITIAL: "1" * 64}
APPENDED = {**INSTALLED, ADDITION: "2" * 64}


class ReadinessTests(unittest.TestCase):
    def test_only_a_ready_runner_with_fresh_workers_can_serve(self):
        marker = Path(self.enterContext(tempfile.TemporaryDirectory())) / "ready"
        self.enterContext(
            patch.dict(
                os.environ, RANGE_PROBE_HOST="", RANGE_ACP_READY_FILE=str(marker)
            )
        )
        self.enterContext(patch.object(deploy.time, "monotonic", return_value=100))
        self.enterContext(patch.object(deploy, "check_http", return_value=True))
        self.enterContext(patch.object(deploy, "probe", return_value=True))
        started = "30000000\n" * len(deploy.WORKERS)
        systemd = self.enterContext(patch.object(deploy, "run", return_value=started))

        self.assertFalse(deploy.healthy())
        target = marker.with_name("other")
        target.touch()
        marker.symlink_to(target)
        self.assertFalse(deploy.healthy())
        marker.unlink()
        marker.touch()
        self.assertTrue(deploy.healthy())

        for last in ("", "0", "invalid", "65000000", "95000000"):
            with self.subTest(worker_start=last):
                systemd.return_value = started.split("\n", 1)[1] + last
                self.assertFalse(deploy.healthy())

    def test_retry_is_bounded_and_only_for_transient_failures(self):
        with patch.object(deploy.time, "sleep"):
            self.assertTrue(deploy.wait_for(Mock(side_effect=[OSError(), True]), 10))
            self.assertFalse(
                deploy.wait_for(
                    Mock(side_effect=subprocess.TimeoutExpired("probe", 1)), 0
                )
            )
            with self.assertRaises(ValueError):
                deploy.wait_for(Mock(side_effect=ValueError()), 10)


class DeploymentTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.old, self.new, self.inputs = root / "old", root / "new", root / "inputs"
        for system in (self.old, self.new):
            config = system / "etc/ainigma"
            config.mkdir(parents=True)
            (config / "range-database-revision").write_text("installed")
        self.inputs.mkdir()
        self.enterContext(
            patch.dict(
                os.environ,
                RANGE_PROBE_HOST="",
                RUNTIME_DIRECTORY=str(root),
                RANGE_MIN_FREE_GIB="20",
            )
        )
        self.enterContext(
            patch.object(range_migrate, "BOOTSTRAP", root / "supabase.env")
        )
        self.enterContext(
            patch.multiple(
                deploy,
                STATE=root,
                ROOTS=root,
                MARKER=root / "maintenance",
                RECORD=root / "deployment.json",
                PROFILE=root / "boot",
                LIVE=root / "live",
                STORE=re.compile(re.escape(str(root)) + "/(old|new)"),
            )
        )
        self.switch_to(self.old, "switch")
        self.release = self.stub("release", return_value=SHA)
        self.approved = self.stub("approved", return_value=True)
        self.fetch = self.stub("fetch")
        self.stub(
            "evaluate",
            return_value={
                "system": ("system.drv", str(self.new)),
                "inputs": ("inputs.drv", str(self.inputs)),
            },
        )
        self.idle = self.stub("probe", return_value=True)
        self.healthy = self.stub("healthy", return_value=True)
        self.disk = self.enterContext(patch.object(deploy.shutil, "disk_usage"))
        self.disk.return_value.free = 100 << 30
        self.stub("run")  # Recovery can stop the systemd build unit.
        self.build = self.stub("build")
        self.switch = self.stub("switch", side_effect=self.switch_to)

    def stub(self, name, **options):
        return self.enterContext(patch.object(deploy, name, **options))

    @staticmethod
    def switch_to(system, action):
        # A test activation must leave the boot profile untouched.
        for link, skip in ((deploy.LIVE, "boot"), (deploy.PROFILE, "test")):
            if action != skip:
                link.unlink(missing_ok=True)
                link.symlink_to(system)

    def database_upgrade(self, **changes):
        config = self.new / "etc/ainigma"
        (config / "range-database-revision").write_text("updated")
        installed = {"host": "a" * 64, "files": INSTALLED, "automatic": []}
        candidate = {**installed, "files": APPENDED, "automatic": [ADDITION], **changes}
        (self.old / "etc/ainigma/range-database.json").write_text(json.dumps(installed))
        (config / "range-database.json").write_text(json.dumps(candidate))

    def assert_open(self, system, outcome=None):
        self.assertEqual(deploy.current(), str(system))
        self.assertFalse(deploy.MARKER.exists())
        if outcome is None:
            self.assertFalse(deploy.RECORD.exists())
        else:
            record = json.loads(deploy.RECORD.read_text())
            self.assertEqual((record["sha"], record["outcome"]), (SHA, outcome))

    def assert_no_retry(self):
        self.fetch.reset_mock()
        self.build.reset_mock()
        deploy.main()
        self.fetch.assert_not_called()
        self.build.assert_not_called()
        self.assertFalse(deploy.MARKER.exists())

    def test_deploys_once_pins_both_generations_and_respects_manual_changes(self):
        self.build.side_effect = lambda _: self.assertTrue(deploy.MARKER.is_file())
        deploy.main()
        self.build.assert_called_once()
        self.assert_open(self.new, "deployed")
        self.assertEqual((deploy.ROOTS / "ainigma-range-previous").resolve(), self.old)
        self.assertEqual((deploy.ROOTS / "ainigma-range-inputs").resolve(), self.inputs)
        self.assert_no_retry()

        self.switch_to(self.old, "switch")
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old, "deployed")

    def test_only_the_challenge_updater_can_clear_its_marker(self):
        marker = json.dumps({"phase": "challenges", "sha": SHA})
        deploy.MARKER.write_text(marker)
        deploy.main()
        self.assertEqual(deploy.MARKER.read_text(), marker)
        self.fetch.assert_not_called()

    def test_unapproved_busy_or_low_disk_hosts_do_not_fetch(self):
        self.approved.return_value = False
        deploy.main()
        self.approved.return_value = True
        self.idle.return_value = False
        deploy.main()
        self.disk.return_value.free = (20 << 30) - 1
        self.idle.return_value = True
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old)
        self.fetch.assert_not_called()
        self.build.assert_not_called()

    def test_work_starting_during_preparation_defers_without_building(self):
        self.idle.side_effect = lambda _: not deploy.MARKER.exists()
        with patch.object(deploy.time, "monotonic", side_effect=[0, 301]):
            deploy.main()
        self.assert_open(self.old)
        self.build.assert_not_called()

    def test_superseded_release_is_never_activated(self):
        self.release.side_effect = lambda: "b" * 40 if self.build.called else SHA
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old)

    def test_build_failure_allows_retry_only_after_cooldown(self):
        self.build.side_effect = subprocess.SubprocessError()
        with self.assertRaises(subprocess.SubprocessError):
            deploy.main()
        self.assert_open(self.old, "build-failed")
        self.assert_no_retry()

        self.build.side_effect = None
        failed_at = json.loads(deploy.RECORD.read_text())["time"]
        with patch.object(deploy.time, "time", return_value=failed_at + 3600):
            deploy.main()
        self.assert_open(self.new, "deployed")

    def test_unhealthy_candidate_is_rolled_back_and_quarantined(self):
        self.healthy.side_effect = lambda *_: deploy.LIVE.resolve() == self.old
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old, "rolled-back")
        self.assert_no_retry()

    def test_partial_switch_waits_for_a_healthy_rollback_before_reopening(self):
        def fail_rollback(system, action):
            if Path(system) == self.old:
                raise subprocess.SubprocessError()
            self.switch_to(system, action)

        self.healthy.side_effect = lambda *_: deploy.LIVE.resolve() == self.old
        self.switch.side_effect = fail_rollback
        with self.assertRaises(subprocess.SubprocessError):
            deploy.main()
        self.assertTrue(deploy.MARKER.exists())
        self.assertNotEqual(deploy.LIVE.resolve(), deploy.PROFILE.resolve())

        self.switch.side_effect = self.switch_to
        self.healthy.side_effect = None
        self.healthy.return_value = False
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assertEqual(deploy.current(), str(self.old))
        self.assertTrue(deploy.MARKER.exists())

        self.healthy.return_value = True
        deploy.main()
        self.assert_open(self.old, "rolled-back")

    def test_only_reviewed_append_only_local_upgrades_can_run(self):
        cases = {
            "host changed": {"host": "b" * 64},
            "edited": {"files": {**APPENDED, INITIAL: "3" * 64}},
            "removed": {"files": {ADDITION: APPENDED[ADDITION]}},
            "inserted": {
                "files": {**APPENDED, EARLIER: "3" * 64},
                "automatic": [EARLIER, ADDITION],
            },
            "unreviewed": {"files": {**APPENDED, LATER: "3" * 64}},
        }
        for reason, changes in cases.items():
            with self.subTest(reason=reason):
                self.database_upgrade(**changes)
                self.assertIsNone(range_migrate.reviewed_upgrade(self.old, self.new))
        self.database_upgrade()
        with patch.dict(os.environ, RANGE_PROBE_HOST="database.example"):
            deploy.main()
        self.assert_open(self.old, "database-review")

    def test_missing_installed_descriptor_requires_manual_review(self):
        self.database_upgrade()
        (self.old / "etc/ainigma/range-database.json").unlink()
        deploy.main()
        self.assert_open(self.old, "database-review")

    def test_upgrade_requires_database_ci_and_credentials(self):
        self.database_upgrade()
        self.approved.side_effect = lambda _sha, required=(): "range-db" not in required
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old)

        self.approved.side_effect = None
        with self.assertRaises(FileNotFoundError):
            deploy.main()
        self.assert_open(self.old)

    def test_reviewed_upgrade_finishes_before_activation(self):
        def migrate(upgrade, *, begin):
            self.assertEqual(upgrade.target, self.new / "etc/ainigma")
            self.assertTrue(deploy.MARKER.is_file())
            self.assertEqual(deploy.current(), str(self.old))
            begin()
            return True

        self.database_upgrade()
        with patch.object(range_migrate, "apply", side_effect=migrate) as apply:
            deploy.main()
            apply.assert_called_once()
        self.assert_open(self.new, "deployed")

    def test_rollback_after_an_upgrade_requires_database_review(self):
        self.database_upgrade()
        self.healthy.side_effect = lambda *_: deploy.LIVE.resolve() == self.old
        with (
            patch.object(range_migrate, "apply", return_value=True),
            self.assertRaises(RuntimeError),
        ):
            deploy.main()
        self.assert_open(self.old, "database-review")
        self.assert_no_retry()

    def test_unexpected_database_history_requires_review(self):
        self.database_upgrade()
        with patch.object(range_migrate, "apply", return_value=False):
            deploy.main()
        self.assert_open(self.old, "database-review")

    def test_interrupted_migration_holds_admission_until_reconciled_without_replay(
        self,
    ):
        def interrupt(_upgrade, *, begin):
            begin()
            raise subprocess.SubprocessError()

        self.database_upgrade()
        with (
            patch.object(range_migrate, "apply", side_effect=interrupt),
            self.assertRaises(subprocess.SubprocessError),
        ):
            deploy.main()
        self.assertTrue(deploy.MARKER.exists())

        with patch.object(
            range_migrate, "apply", side_effect=[RuntimeError(), True]
        ) as reconcile:
            with self.assertRaises(RuntimeError):
                deploy.main()
            self.assertTrue(deploy.MARKER.exists())
            deploy.main()
            for call in reconcile.call_args_list:
                self.assertIsNone(call.kwargs["begin"])
        self.assert_open(self.old, "database-review")
