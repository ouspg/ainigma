import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_deploy

SHA = "a" * 40
SUPERSEDED = "b" * 40


class WorkerReadinessTests(unittest.TestCase):
    def setUp(self):
        self.command = self.enterContext(patch.object(range_deploy, "run"))
        self.enterContext(
            patch.object(range_deploy.time, "monotonic", return_value=100)
        )

    def test_all_workers_have_outlived_previous_heartbeat_window(self):
        self.assertIn("ainigma-range-runner", range_deploy.WORKERS)
        self.assertIn("ainigma-range-gateway", range_deploy.WORKERS)
        self.command.return_value = "64999999\n" * len(range_deploy.WORKERS)
        self.assertTrue(range_deploy.workers_ready())
        self.command.assert_called_once_with(
            "systemctl",
            "show",
            "-p",
            "ActiveEnterTimestampMonotonic",
            "--value",
            *range_deploy.WORKERS,
        )

    def test_fresh_restart_or_missing_timestamp_is_not_ready(self):
        starts = "30000000\n" * (len(range_deploy.WORKERS) - 1)
        for last in ("65000000", "95000000", "0", ""):
            with self.subTest(last=last):
                self.command.return_value = starts + last
                self.assertFalse(range_deploy.workers_ready())

    def test_malformed_timestamp_fails_closed(self):
        self.command.return_value = "1000000\n30000000\ninvalid"
        with self.assertRaises(ValueError):
            range_deploy.workers_ready()

    def test_running_services_require_the_same_ready_file_as_the_catalog(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        marker = root / "ready"
        self.enterContext(
            patch.dict(
                os.environ,
                {"RANGE_PROBE_HOST": "", "RANGE_ACP_READY_FILE": str(marker)},
            )
        )
        self.enterContext(patch.object(range_deploy, "check_http", return_value=True))
        self.enterContext(patch.object(range_deploy, "probe", return_value=True))
        self.command.return_value = "1000000\n" * len(range_deploy.WORKERS)
        self.assertFalse(range_deploy.healthy())
        target = root / "another-file"
        target.touch()
        marker.symlink_to(target)
        self.assertFalse(range_deploy.healthy())
        marker.unlink()
        marker.touch()
        self.assertTrue(range_deploy.healthy())


class DeploymentTests(unittest.TestCase):
    def setUp(self):
        temporary = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.state = temporary / "state"
        self.roots = temporary / "roots"
        self.store = temporary / "store"
        for directory in (self.state, self.roots, self.store):
            directory.mkdir()

        self.previous = str(self.store / ("1" * 32 + "-nixos-system-ainigma-range-old"))
        self.candidate = str(
            self.store / ("2" * 32 + "-nixos-system-ainigma-range-new")
        )
        self.inputs = str(self.store / ("3" * 32 + "-range-build-inputs"))
        self.drvs = {
            "system": (self.candidate + ".drv", self.candidate),
            "inputs": (self.inputs + ".drv", self.inputs),
        }
        for system in (self.previous, self.candidate):
            self.set_database_version(system, "old-database")
        Path(self.inputs).mkdir()
        self.profile = temporary / "system"
        self.live = temporary / "current-system"
        self.profile.symlink_to(self.previous)
        self.live.symlink_to(self.previous)
        self.marker = self.state / "maintenance"
        self.record = self.state / "deployment.json"

        self.enterContext(
            patch.multiple(
                range_deploy,
                STATE=self.state,
                ROOTS=self.roots,
                PROFILE=self.profile,
                LIVE=self.live,
                RECORD=self.record,
                MARKER=self.marker,
                STORE=re.compile(
                    re.escape(str(self.store)) + r"/[0-9a-z]{32}-[a-zA-Z0-9+._?=-]+"
                ),
            )
        )
        self.release = self.enterContext(
            patch.object(range_deploy, "release", return_value=SHA)
        )
        self.approved = self.enterContext(
            patch.object(range_deploy, "approved", return_value=True)
        )
        self.fetch = self.enterContext(patch.object(range_deploy, "fetch"))
        self.enterContext(
            patch.object(range_deploy, "evaluate", return_value=self.drvs)
        )
        self.probe = self.enterContext(
            patch.object(range_deploy, "probe", return_value=True)
        )
        self.healthy = self.enterContext(
            patch.object(range_deploy, "healthy", return_value=True)
        )
        self.disk_space = self.enterContext(
            patch.object(
                range_deploy.shutil,
                "disk_usage",
                return_value=SimpleNamespace(free=100 * 1024**3),
            )
        )
        self.enterContext(
            patch.object(
                range_deploy, "wait_for", side_effect=lambda check, seconds: check()
            )
        )
        self.enterContext(patch.object(range_deploy.time, "sleep"))

        self.commands = []
        self.fail_build = False
        self.fail_rollback = False
        self.release_during_build = SHA
        self.enterContext(
            patch.object(range_deploy, "run", side_effect=self.run_command)
        )

    def set_database_version(self, system, version):
        revision = Path(system) / "etc/ainigma/range-database-revision"
        revision.parent.mkdir(parents=True, exist_ok=True)
        revision.write_text(version)

    def set_link(self, path, target):
        path.unlink()
        path.symlink_to(target)

    def run_command(self, *args, **kwargs):
        command = tuple(map(str, args))
        self.commands.append(command)
        if command == ("systemctl", "start", range_deploy.BUILD):
            self.assertTrue(
                self.marker.exists(), "Build must have a durable maintenance marker"
            )
            self.release.return_value = self.release_during_build
            if self.fail_build:
                raise subprocess.CalledProcessError(1, args)
        elif command == ("systemctl", "stop", range_deploy.BUILD):
            pass
        elif command[:2] == ("nix-store", "--check-validity"):
            self.assertCountEqual(command[2:], [self.inputs, self.candidate])
        elif command[:4] == ("nix-env", "--profile", str(self.profile), "--set"):
            self.assertTrue(self.marker.exists())
            self.set_link(self.profile, command[4])
        elif command[0].endswith("/bin/switch-to-configuration"):
            system = str(Path(command[0]).parents[1])
            action = command[1]
            self.assertEqual(json.loads(self.marker.read_text())["phase"], "switching")
            if system == self.previous and self.fail_rollback:
                raise subprocess.CalledProcessError(1, args)
            if action in ("test", "switch"):
                self.set_link(self.live, system)
            elif action != "boot":
                self.fail(f"Unexpected activation action {action}")
        else:
            self.fail(f"Unexpected command {command}")
        return ""

    def assert_active(self, system):
        self.assertEqual(range_deploy.current(), system)

    def assert_outcome(self, outcome):
        record = json.loads(self.record.read_text())
        self.assertEqual(record["sha"], SHA)
        self.assertEqual(record["outcome"], outcome)

    def assert_noop(self):
        commands = self.commands.copy()
        fetches = self.fetch.call_count
        range_deploy.main()
        self.assertEqual(self.commands, commands)
        self.assertEqual(self.fetch.call_count, fetches)
        self.assertFalse(self.marker.exists())

    def test_system_deployment_leaves_challenge_recovery_to_its_owner(self):
        recovery = json.dumps({"phase": "challenges", "step": "activating", "sha": SHA})
        self.marker.write_text(recovery)
        range_deploy.main()
        self.assertEqual(self.marker.read_text(), recovery)
        self.release.assert_not_called()
        self.probe.assert_not_called()

    def test_success_and_duplicate_release_is_noop(self):
        range_deploy.main()

        self.assert_active(self.candidate)
        self.assert_outcome("deployed")
        self.assertEqual(
            (self.roots / "ainigma-range-previous").resolve(), Path(self.previous)
        )
        self.assertEqual(
            (self.roots / "ainigma-range-inputs").resolve(), Path(self.inputs)
        )
        self.assertFalse(self.marker.exists())
        self.assert_noop()

    def test_manual_generation_change_blocks_redeployment_of_same_release(self):
        range_deploy.main()
        self.set_link(self.profile, self.previous)
        self.set_link(self.live, self.previous)
        with self.assertRaisesRegex(RuntimeError, "changed manually"):
            range_deploy.main()
        self.fetch.assert_called_once_with(SHA)
        self.assert_active(self.previous)
        self.assertFalse(self.marker.exists())

    def test_unhealthy_previous_generation_keeps_admission_closed_after_rollback(self):
        test_switch = (self.candidate + "/bin/switch-to-configuration", "test")
        self.healthy.side_effect = lambda: test_switch not in self.commands
        with self.assertRaises(RuntimeError):
            range_deploy.main()

        self.assert_active(self.previous)
        self.assertTrue(self.marker.exists())

        self.healthy.side_effect = None
        commands = self.commands.copy()
        range_deploy.main()
        self.assertEqual(self.commands, commands)
        self.assert_active(self.previous)
        self.assert_outcome("rolled-back")
        self.assertFalse(self.marker.exists())

    def test_interrupted_switch_recovers_previous_generation(self):
        plan = {
            "sha": SHA,
            "previous": self.previous,
            "system": self.candidate,
            "inputs": self.inputs,
            "database": "old-database",
            "phase": "switching",
        }
        range_deploy.write(self.marker, json.dumps(plan))
        # A crash can leave the live generation and boot profile out of sync.
        self.set_link(self.live, self.candidate)

        range_deploy.main()

        self.assert_active(self.previous)
        self.assert_outcome("rolled-back")
        self.assertFalse(self.marker.exists())
        self.fetch.assert_not_called()
        self.assert_noop()

    def test_build_failure_reopens_admission_with_retry_cooldown(self):
        self.fail_build = True
        with self.assertRaises(subprocess.CalledProcessError):
            range_deploy.main()

        self.assert_active(self.previous)
        self.assert_outcome("build-failed")
        self.assertFalse(self.marker.exists())
        self.assert_noop()

        self.fail_build = False
        failed_at = json.loads(self.record.read_text())["time"]
        with patch.object(range_deploy.time, "time", return_value=failed_at + 1800):
            range_deploy.main()
        self.assert_outcome("deployed")
        self.assert_active(self.candidate)

    def test_unhealthy_candidate_rolls_back_and_quarantines_release(self):
        self.healthy.side_effect = lambda: self.live.resolve() == Path(self.previous)
        with self.assertRaises(RuntimeError):
            range_deploy.main()

        self.assert_active(self.previous)
        self.assert_outcome("rolled-back")
        self.assertFalse(self.marker.exists())
        self.assert_noop()

    def test_failed_rollback_keeps_marker_and_recovers_on_retry(self):
        self.healthy.side_effect = lambda: self.live.resolve() == Path(self.previous)
        self.fail_rollback = True
        with self.assertRaises(subprocess.CalledProcessError):
            range_deploy.main()
        self.assertTrue(self.marker.exists())
        self.assertEqual(json.loads(self.marker.read_text())["phase"], "switching")

        self.fail_rollback = False
        range_deploy.main()

        self.assert_active(self.previous)
        self.assert_outcome("rolled-back")
        self.assertFalse(self.marker.exists())
        self.assert_noop()

    def test_database_revision_change_requires_review(self):
        self.set_database_version(self.candidate, "new-database")
        range_deploy.main()

        self.assert_active(self.previous)
        self.assert_outcome("database-review")
        self.assertFalse(self.marker.exists())
        self.assert_noop()

    def test_busy_range_leaves_current_generation_running(self):
        self.probe.return_value = False
        range_deploy.main()

        self.assert_active(self.previous)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.record.exists())
        self.fetch.assert_not_called()
        self.assertFalse(self.commands)

    def test_work_starting_during_preparation_reopens_admission(self):
        self.probe.side_effect = [True, False]
        range_deploy.main()

        self.assert_active(self.previous)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.record.exists())
        self.fetch.assert_called_once_with(SHA)
        self.assertNotIn(("systemctl", "start", range_deploy.BUILD), self.commands)

    def test_low_disk_space_defers_before_fetch_or_build(self):
        self.disk_space.return_value = SimpleNamespace(free=15 * 1024**3 - 1)
        with self.assertRaises(RuntimeError):
            range_deploy.main()

        self.assert_active(self.previous)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.record.exists())
        self.fetch.assert_not_called()
        self.assertFalse(self.commands)

    def test_superseded_release_during_build_is_not_activated(self):
        self.release_during_build = SUPERSEDED
        with self.assertRaises(RuntimeError):
            range_deploy.main()

        self.assert_active(self.previous)
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.record.exists())
        self.assertFalse(
            any(
                command[0].endswith("/switch-to-configuration")
                for command in self.commands
            )
        )

    def test_unapproved_release_is_not_fetched_or_built(self):
        self.approved.return_value = False
        range_deploy.main()

        self.assert_active(self.previous)
        self.fetch.assert_not_called()
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.commands)


if __name__ == "__main__":
    unittest.main()
