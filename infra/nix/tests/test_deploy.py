import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_deploy as deploy
import range_migrate

SHA = "a" * 40
TIP = "b" * 40
PREVIOUS_SHA = "c" * 40
EARLIER, INITIAL, ADDITION, LATER = (
    f"200001{day:02}000000_migration.sql" for day in range(1, 5)
)
INSTALLED = {INITIAL: "1" * 64}
APPENDED = {**INSTALLED, ADDITION: "2" * 64}
MULTIPLE = {LATER: "3" * 64, **APPENDED}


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
        self.ancestor_candidates = self.stub("ancestor_candidates", return_value=[])
        self.on_branch = self.stub("on_branch", return_value=False)
        self.evaluate = self.stub(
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
        self.publish = self.enterContext(patch.object(deploy.range_version, "publish"))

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
        installed = {"host": "a" * 64, "files": INSTALLED}
        candidate = {**installed, "files": APPENDED, **changes}
        (self.old / "etc/ainigma/range-database.json").write_text(json.dumps(installed))
        (config / "range-database.json").write_text(json.dumps(candidate))

    def write_bootstrap_password(self):
        range_migrate.BOOTSTRAP.write_text(f"POSTGRES_PASSWORD={'x' * 24}\n")

    def assert_open(self, system, outcome=None, *, sha=SHA):
        self.assertEqual(deploy.current(), str(system))
        self.assertFalse(deploy.MARKER.exists())
        if outcome is None:
            self.assertFalse(deploy.RECORD.exists())
        else:
            record = json.loads(deploy.RECORD.read_text())
            self.assertEqual((record["sha"], record["outcome"]), (sha, outcome))

    def record_current(self, sha):
        record = {
            "sha": sha,
            "previous": str(self.old),
            "system": str(self.old),
            "outcome": "deployed",
        }
        deploy.write(deploy.RECORD, json.dumps(record))

    def set_pending_tip(self, candidate):
        self.release.return_value = TIP
        self.approved.side_effect = lambda sha, **_: sha == SHA
        self.ancestor_candidates.return_value = [candidate] if candidate else []
        self.on_branch.return_value = True

    def test_bad_cache_does_not_close_admission_or_trigger_recompilation(self):
        with (
            patch.dict(os.environ, RANGE_CACHE_ENABLED="1", RANGE_CACHE_PUBLIC_KEY="key"),
            patch.object(deploy.range_cache, "restore", side_effect=ValueError),
            self.assertRaises(ValueError),
        ):
            deploy.main()
        self.assert_open(self.old)
        self.build.assert_not_called()
        self.switch.assert_not_called()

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
        self.ancestor_candidates.assert_not_called()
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
        self.ancestor_candidates.assert_not_called()
        self.build.assert_not_called()

    def test_unapproved_tip_deploys_newest_approved_ancestor_after_recorded_commit(self):
        self.record_current(PREVIOUS_SHA)
        self.set_pending_tip(SHA)

        def find_candidate(tip, previous):
            self.fetch.assert_called_once_with(tip)
            self.assertEqual((tip, previous), (TIP, PREVIOUS_SHA))
            return ["d" * 40, SHA]

        self.ancestor_candidates.side_effect = find_candidate
        deploy.main()

        self.evaluate.assert_called_once_with(SHA)
        self.approved.assert_any_call("d" * 40)
        self.assertEqual(self.publish.call_args_list[0].args[:2], (PREVIOUS_SHA, TIP))
        self.assertEqual(self.publish.call_args.args[:2], (SHA, TIP))
        self.on_branch.assert_called_once_with(SHA, TIP)
        self.approved.assert_any_call(SHA, required=deploy.PLATFORM_JOBS)
        self.assert_open(self.new, "deployed")

    def test_unapproved_tip_without_eligible_ancestor_keeps_current_generation(self):
        self.record_current(SHA)
        self.set_pending_tip(None)

        deploy.main()

        self.ancestor_candidates.assert_called_once_with(TIP, SHA)
        self.evaluate.assert_not_called()
        self.build.assert_not_called()
        self.assert_open(self.old, "deployed")

    def test_unapproved_tip_skips_already_deployed_ancestor(self):
        self.record_current(SHA)
        self.set_pending_tip(SHA)

        deploy.main()

        self.ancestor_candidates.assert_called_once_with(TIP, SHA)
        self.evaluate.assert_not_called()
        self.build.assert_not_called()
        self.assert_open(self.old, "deployed")

    def test_ancestor_that_loses_approval_is_never_activated(self):
        self.record_current(PREVIOUS_SHA)
        self.set_pending_tip(SHA)
        self.approved.side_effect = lambda sha, **_: sha == SHA and not self.build.called

        with self.assertRaises(RuntimeError):
            deploy.main()

        self.evaluate.assert_called_once_with(SHA)
        self.approved.assert_has_calls(
            [call(TIP), call(SHA), call(SHA, required=deploy.PLATFORM_JOBS)]
        )
        self.switch.assert_not_called()
        self.assert_open(self.old, "deployed", sha=PREVIOUS_SHA)

    def test_work_starting_during_preparation_defers_without_building(self):
        self.idle.side_effect = lambda _: not deploy.MARKER.exists()
        with patch.object(deploy.time, "monotonic", side_effect=[0, 301]):
            deploy.main()
        self.assert_open(self.old)
        self.build.assert_not_called()

    def test_branch_advancing_during_build_allows_activation(self):
        self.release.side_effect = lambda: TIP if self.build.called else SHA
        self.on_branch.return_value = True

        deploy.main()

        self.on_branch.assert_called_once_with(SHA, TIP)
        self.approved.assert_any_call(SHA, required=deploy.PLATFORM_JOBS)
        self.assert_open(self.new, "deployed")

    def test_branch_diverging_during_build_prevents_activation(self):
        self.release.side_effect = lambda: TIP if self.build.called else SHA
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.on_branch.assert_called_once_with(SHA, TIP)
        self.switch.assert_not_called()
        self.assert_open(self.old)

    def test_identical_outputs_require_fresh_approval_before_claiming_new_version(self):
        self.record_current(PREVIOUS_SHA)
        self.evaluate.return_value["system"] = ("old.drv", str(self.old))
        deploy.pin("range-inputs", str(self.inputs))
        self.approved.side_effect = [True, False]
        with self.assertRaises(RuntimeError):
            deploy.main()
        self.assert_open(self.old, "deployed", sha=PREVIOUS_SHA)
        self.assertEqual(self.publish.call_args.args[:2], (PREVIOUS_SHA, SHA))

    def test_build_failure_allows_retry_only_after_cooldown(self):
        self.record_current(PREVIOUS_SHA)
        self.build.side_effect = subprocess.SubprocessError()
        with self.assertRaises(subprocess.SubprocessError):
            deploy.main()
        self.assert_open(self.old, "build-failed")
        self.assert_no_retry()

        self.set_pending_tip(SHA)
        deploy.main()
        self.ancestor_candidates.assert_called_once_with(TIP, SHA)
        self.assertEqual(self.publish.call_args.args[:2], (PREVIOUS_SHA, TIP))
        self.build.assert_not_called()
        self.assert_open(self.old, "build-failed")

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

    def test_only_append_only_local_upgrades_can_run(self):
        cases = {
            "host changed": {"host": "b" * 64},
            "edited": {"files": {**APPENDED, INITIAL: "3" * 64}},
            "removed": {"files": {ADDITION: APPENDED[ADDITION]}},
            "inserted": {"files": {**APPENDED, EARLIER: "3" * 64}},
            "malformed name": {
                "files": {**APPENDED, f"{LATER[:14]}_invalid-name.sql": "3" * 64}
            },
            "duplicate version": {
                "files": {**APPENDED, f"{ADDITION[:14]}_duplicate.sql": "3" * 64}
            },
            "unchanged": {"files": INSTALLED},
        }
        for reason, changes in cases.items():
            with self.subTest(reason=reason):
                self.database_upgrade(**changes)
                self.assertIsNone(range_migrate.append_only_upgrade(self.old, self.new))
        self.database_upgrade()
        with patch.dict(os.environ, RANGE_PROBE_HOST="database.example"):
            deploy.main()
        self.assert_open(self.old, "database-review")

    def test_legacy_installed_descriptor_can_upgrade(self):
        self.database_upgrade()
        path = self.old / "etc/ainigma/range-database.json"
        descriptor = json.loads(path.read_text())
        path.write_text(json.dumps(dict(descriptor, legacy_metadata=[])))
        upgrade = range_migrate.append_only_upgrade(self.old, self.new)
        self.assertEqual(upgrade.after, [INITIAL, ADDITION])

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

    def test_applies_one_appended_migration_before_activation(self):
        self.assert_database_upgrade_deploys(APPENDED)

    def test_applies_multiple_appended_migrations_before_activation(self):
        self.assert_database_upgrade_deploys(MULTIPLE)

    def assert_database_upgrade_deploys(self, files):
        self.database_upgrade(files=files)
        self.write_bootstrap_password()
        expected_approval = call(SHA, required=(*deploy.PLATFORM_JOBS, "range-db"))
        responses = iter([INITIAL, "", "\n".join(sorted(files)), ""])

        def run(*args, **_):
            self.switch.assert_not_called()
            self.assertTrue(deploy.MARKER.is_file())
            if args[0] == "supabase":
                self.assertEqual(
                    self.approved.call_args_list, [call(SHA), expected_approval]
                )
                self.assertEqual(
                    json.loads(deploy.MARKER.read_text())["phase"], "migrating"
                )
                migrations = Path(args[2]) / "supabase/migrations"
                self.assertEqual(
                    migrations.readlink(), self.new / "etc/ainigma/range-migrations"
                )
            return next(responses)

        with patch.object(range_migrate, "run", side_effect=run) as commands:
            deploy.main()
        history, push, checked, vault = (
            command.args for command in commands.call_args_list
        )
        self.assertEqual(history[0], "psql")
        self.assertEqual(history, checked)
        self.assertIn(
            "from supabase_migrations.schema_migrations order by version", history[-1]
        )
        self.assertEqual(push[0], "supabase")
        self.assertIn("--skip-vault", push)
        self.assertEqual(vault[:-2], history[:-2])
        self.assertEqual(vault[-2:], ("-f", self.new / "etc/ainigma/range-vault.sql"))
        self.assertEqual(
            self.approved.call_args_list, [call(SHA), expected_approval, expected_approval]
        )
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
        self.write_bootstrap_password()
        with patch.object(range_migrate, "run", return_value=EARLIER) as command:
            deploy.main()
        command.assert_called_once()
        self.assertEqual(command.call_args.args[0], "psql")
        self.assert_open(self.old, "database-review")

    def test_interrupted_migration_holds_admission_until_reconciled_without_replay(
        self,
    ):
        self.database_upgrade(files=MULTIPLE)
        self.write_bootstrap_password()
        with (
            patch.object(
                range_migrate, "run", side_effect=[INITIAL, subprocess.SubprocessError()]
            ),
            self.assertRaises(subprocess.SubprocessError),
        ):
            deploy.main()
        self.assertTrue(deploy.MARKER.exists())

        with (
            patch.object(
                range_migrate, "run", return_value=f"{INITIAL}\n{ADDITION}"
            ) as partial,
            self.assertRaisesRegex(RuntimeError, "Partial migration history"),
        ):
            deploy.main()
        partial.assert_called_once()
        self.assertTrue(deploy.MARKER.exists())

        with patch.object(
            range_migrate, "run", side_effect=["\n".join(sorted(MULTIPLE)), ""]
        ) as reconcile:
            deploy.main()
        history, vault = (command.args for command in reconcile.call_args_list)
        self.assertEqual(history[0], "psql")
        self.assertEqual(vault[-2:], ("-f", self.new / "etc/ainigma/range-vault.sql"))
        self.assert_open(self.old, "database-review")
