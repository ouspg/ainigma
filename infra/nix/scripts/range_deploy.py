"""Deploy the system profile and share admission control with catalog updates."""

import json
import os
import re
import shutil
import stat
import subprocess
import time
from pathlib import Path

from range_migrate import automatic, migrate, reconcile
from range_release import STATE, STORE, approved, evaluate, fetch, release, run

PROFILE = Path("/nix/var/nix/profiles/system")
LIVE = Path("/run/current-system")
ROOTS = Path("/nix/var/nix/gcroots")
MARKER = STATE / "maintenance"
RECORD = STATE / "deployment.json"
BUILD = "ainigma-range-build.service"
WORKERS = (
    "ainigma-artifact-builder",
    "ainigma-ingress-worker",
    "ainigma-sandbox-worker",
    "ainigma-range-gateway",
    "ainigma-range-runner",
)


def write(path, data):
    temporary = path.with_suffix(".tmp")
    with temporary.open("w") as file:
        file.write(data)
        file.flush()
        os.fsync(file.fileno())
    temporary.replace(path)
    sync_directory(path.parent)


def sync_directory(path):
    fd = os.open(path, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def pin(name, target):
    temporary = ROOTS / f".ainigma-{name}"
    temporary.unlink(missing_ok=True)
    temporary.symlink_to(target)
    temporary.replace(ROOTS / f"ainigma-{name}")
    sync_directory(ROOTS)


def probe(kind):
    host = os.environ["RANGE_PROBE_HOST"]
    command = [os.environ["RANGE_PROBE"]]
    if host:
        command = [
            "ssh",
            "-F",
            "/dev/null",
            "-T",
            "-oBatchMode=yes",
            "-oIdentitiesOnly=yes",
            "-oStrictHostKeyChecking=yes",
            "-oUserKnownHostsFile=/etc/ainigma-range-probe.known_hosts",
            "-oGlobalKnownHostsFile=/dev/null",
            "-oConnectTimeout=5",
            "-i",
            Path(os.environ["CREDENTIALS_DIRECTORY"]) / "probe",
            f"ainigma-probe@{host}",
        ]
    result = run(*command, input=kind + "\n")
    if result not in ("yes", "no"):
        raise ValueError("Invalid database probe response")
    return result == "yes"


def check_http():
    site = Path("/etc/ainigma-range.env").read_text()
    (host,) = re.findall(r"^RANGE_ORIGIN=https://([a-z0-9.-]+)$", site, re.MULTILINE)
    credentials = Path("/run/ainigma-range-credentials/api.env").read_text()
    (key,) = re.findall(
        r"^RANGE_PUBLISHABLE_KEY=(sb_publishable_[a-zA-Z0-9_-]+)$",
        credentials,
        re.MULTILINE,
    )
    curl = (
        "curl",
        "-q",
        "--noproxy",
        "*",
        "-sS",
        "-m",
        "5",
        "-o",
        "/dev/null",
        "-w",
        "%{http_code}",
    )
    local = (*curl, "--resolve", f"{host}:443:127.0.0.1")
    return (
        run(*local, f"https://{host}/") == "200"
        and run(*local, f"https://{host}/v1/session") == "401"
        and run(*local, f"https://{host}/v1/catalog") == "401"
        and run(*local, "-X", "POST", f"https://{host}/v1/runner/lease") == "404"
        and run(
            *curl,
            "-H",
            "@-",
            os.environ["RANGE_AUTH_ORIGIN"] + "/auth/v1/health",
            input=f"apikey: {key}\n",
        )
        == "200"
    )


def workers_ready(workers=WORKERS):
    # A heartbeat from the previous process can pass private.worker_recent for
    # 35 seconds. Only wait out that window for services that actually restarted.
    stamps = run(
        "systemctl", "show", "-p", "ActiveEnterTimestampMonotonic", "--value", *workers
    )
    starts = [int(value) for value in stamps.split()]
    cutoff = (time.monotonic() - 35) * 1_000_000
    return len(starts) == len(workers) and all(0 < start < cutoff for start in starts)


def healthy():
    units = ["ainigma-range-credentials", "ainigma-range-api", "caddy", *WORKERS]
    if not os.environ["RANGE_PROBE_HOST"]:
        units.append("supabase")
    try:
        for unit in units:
            run("systemctl", "is-active", "--quiet", unit)
        # Match the API's readiness rule. A running process alone does not
        # mean the console can schedule an evaluation.
        marker = Path(os.environ["RANGE_ACP_READY_FILE"])
        return (
            workers_ready()
            and marker.is_absolute()
            and stat.S_ISREG(marker.lstat().st_mode)
            and check_http()
            and probe("health")
        )
    except (subprocess.SubprocessError, OSError, ValueError) as error:
        print(f"Health probe failed ({type(error).__name__})")
        return False


def wait_for(check, seconds):
    deadline = time.monotonic() + seconds
    while not check():
        if time.monotonic() >= deadline:
            return False
        time.sleep(5)
    return True


def current():
    path = str(LIVE.resolve(strict=True))
    if not STORE.fullmatch(path) or path != str(PROFILE.resolve(strict=True)):
        raise RuntimeError(
            "Running and boot system differ, manual reconciliation required"
        )
    return path


def switch(system, action):
    if not STORE.fullmatch(system):
        raise ValueError("Invalid system path")
    print(f"Activating {system} ({action})")
    if action != "test":
        run("nix-env", "--profile", PROFILE, "--set", system, timeout=120)
    run(f"{system}/bin/switch-to-configuration", action, timeout=300)


def record(plan, outcome):
    write(RECORD, json.dumps(dict(plan, outcome=outcome, time=int(time.time()))))
    print(f"{plan['sha']} {outcome}")


def mark(plan, **changes):
    plan.update(changes)
    write(MARKER, json.dumps(plan))


def reopen():
    MARKER.unlink()
    sync_directory(STATE)


def recover():
    plan = json.loads(MARKER.read_text())
    if plan["phase"] == "challenges":
        print("Waiting for the challenge updater to recover its checkout")
        return
    previous = plan["previous"]
    if plan["phase"] == "switching":
        # A crash may have left a partial test switch, boot update or rollback.
        switch(previous, "switch")
        # If a dependency is down, retry the health check without repeatedly
        # rewriting the system profile and bootloader.
        mark(plan, phase="restored")
    if plan["phase"] == "migrating":
        # A killed CLI may already have committed. Verify the ledger and
        # restore Vault policy, never replay a failed migration on recovery.
        if current() != previous or not automatic(previous, plan["system"]):
            raise RuntimeError("Cannot reconcile database with the active generation")
        reconcile(previous, plan["system"])
        record(plan, "database-review")
    elif plan["phase"] == "restored":
        # Restoring the system profile cannot undo committed SQL.
        record(plan, "database-review" if plan.get("migrated") else "rolled-back")
    elif plan["phase"] == "draining":
        run("systemctl", "stop", BUILD, timeout=120)
    else:
        raise ValueError("Unknown maintenance phase")
    if current() != previous or not wait_for(healthy, 120):
        raise RuntimeError("Previous generation unhealthy, admission remains closed")
    reopen()


def database_version(system):
    return (Path(system) / "etc/ainigma/range-database-revision").read_text().strip()


def build(drvs):
    write(
        STATE / "build.env",
        "".join(f"{key.upper()}_DRV={drv}\n" for key, (drv, _) in drvs.items()),
    )
    run("systemctl", "start", BUILD, timeout=5500)
    # Only use root-evaluated paths, never symlinks in the builder's directory.
    run("nix-store", "--check-validity", *(out for _, out in drvs.values()))


def deploy(plan, drvs):
    system = plan["system"]
    previous = plan["previous"]
    mark(plan, phase="draining")
    try:
        if not wait_for(lambda: probe("idle"), 300):
            print("Work still active, deferring update")
            return
        try:
            build(drvs)
        except subprocess.SubprocessError:
            record(plan, "build-failed")
            raise
        changed = database_version(system) != plan["database"]
        if changed and not automatic(previous, system):
            record(plan, "database-review")
            return
        required = ("build", "range-db", "promote") if changed else ("build", "promote")

        def verify_release():
            if (
                current() != previous
                or release() != plan["sha"]
                or not approved(plan["sha"], required=required)
                or not probe("idle")
            ):
                raise RuntimeError("Release, active generation or idle status changed")

        verify_release()
        if system != previous:
            pin("range-previous", previous)
            if changed:
                if not migrate(previous, system, lambda: mark(plan, phase="migrating")):
                    record(plan, "database-review")
                    return
                verify_release()
            mark(plan, phase="switching", migrated=changed)
            switch(system, "test")
            if not wait_for(healthy, 120):
                raise RuntimeError("Candidate failed health checks")
            switch(system, "boot")
        if current() != system or not healthy():
            raise RuntimeError("Active generation failed verification")
        pin("range-inputs", plan["inputs"])
        record(plan, "deployed")
        reopen()
    finally:
        if MARKER.exists() and plan["phase"] != "migrating":
            recover()


def already_handled(sha, previous):
    if not RECORD.exists():
        return False
    last = json.loads(RECORD.read_text())
    if last["sha"] != sha:
        return False
    outcome = last["outcome"]
    if outcome == "deployed":
        if last["system"] != previous:
            raise RuntimeError(
                "System changed manually, refusing automatic redeployment"
            )
        return True
    if last["previous"] != previous:
        return False
    return outcome in ("rolled-back", "database-review") or (
        outcome == "build-failed" and time.time() - last["time"] < 1800
    )


def main():
    if MARKER.exists():
        return recover()
    sha = release()
    previous = current()
    if already_handled(sha, previous):
        return
    if not approved(sha):
        print(f"Waiting for successful promotion of {sha}")
        return
    if shutil.disk_usage("/nix/store").free < 15 * 1024**3:
        raise RuntimeError("Less than 15 GiB free in the Nix store")
    # Do not keep closing admission during long evaluations. The probe under
    # maintenance still handles starts that raced with fetch and evaluation.
    if not probe("idle"):
        print("Range busy, deferring update without interrupting admission")
        return
    print(f"Preparing {sha}")
    fetch(sha)
    drvs = evaluate(sha)
    plan = {
        "sha": sha,
        "previous": previous,
        "system": drvs["system"][1],
        "inputs": drvs["inputs"][1],
        "database": database_version(previous),
    }
    if not healthy():
        raise RuntimeError("Current generation unhealthy, deferring deployment")
    if previous == plan["system"] and (
        ROOTS / "ainigma-range-inputs"
    ).resolve() == Path(plan["inputs"]):
        record(plan, "deployed")
        return
    deploy(plan, drvs)


if __name__ == "__main__":
    main()
