"""Deploy the system profile and share admission control with catalog updates."""

import json
import os
import re
import shutil
import stat
import subprocess
import time
from pathlib import Path

import range_cache
import range_migrate
import range_version
from range_release import (
    PLATFORM_JOBS,
    STATE,
    STORE,
    ancestor_candidates,
    approved,
    cache_enabled,
    evaluate,
    fetch,
    on_branch,
    release,
    run,
)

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
    else:
        command = [os.environ["RANGE_PROBE"]]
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
        "-m5",
        "-o/dev/null",
        "-w%{http_code}",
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


def check_health():
    units = ["ainigma-range-credentials", "ainigma-range-api", "caddy", *WORKERS]
    if not os.environ["RANGE_PROBE_HOST"]:
        units.append("supabase")
    for unit in units:
        run("systemctl", "is-active", "--quiet", unit)
    marker = Path(os.environ["RANGE_ACP_READY_FILE"])
    return (
        workers_ready()
        and marker.is_absolute()
        and stat.S_ISREG(marker.lstat().st_mode)
        and check_http()
        and probe("health")
    )


def wait_for(check, seconds, *, retry=(OSError, subprocess.SubprocessError)):
    deadline = time.monotonic() + seconds
    while True:
        try:
            if check():
                return True
        except retry as error:
            print(f"Readiness check failed ({type(error).__name__})")
        if time.monotonic() >= deadline:
            return False
        time.sleep(5)


def healthy(seconds=0):
    return wait_for(
        check_health, seconds, retry=(OSError, subprocess.SubprocessError, ValueError)
    )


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
    phase = plan["phase"]
    if phase == "challenges":
        return
    previous = plan["previous"]
    if phase == "draining":
        run("systemctl", "stop", BUILD, timeout=120)
    elif phase == "migrating":
        upgrade = range_migrate.append_only_upgrade(previous, plan["system"])
        if current() != previous or upgrade is None:
            raise RuntimeError("Cannot reconcile database with the active generation")
        range_migrate.apply(upgrade, begin=None)
        record(plan, "database-review")
    elif phase in ("switching", "restored"):
        if phase == "switching":
            # Persist the rollback before waiting so a retry only rechecks health.
            switch(previous, "switch")
            mark(plan, phase="restored")
        # Restoring the system profile cannot undo committed SQL.
        record(plan, "database-review" if plan.get("migrated") else "rolled-back")
    else:
        raise ValueError("Unknown maintenance phase")
    if current() != previous or not healthy(120):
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


def verify_release(plan, jobs):
    tip = release()
    plan.update(tip=tip, checked_at=int(time.time()))
    if (
        current() != plan["previous"]
        or (tip != plan["sha"] and not on_branch(plan["sha"], tip))
        or not approved(plan["sha"], required=jobs)
        or not probe("idle")
    ):
        raise RuntimeError("Release, active generation or idle status changed")


def activate(plan):
    previous, system = plan["previous"], plan["system"]
    upgrade = None
    if database_version(system) != plan["database"]:
        upgrade = range_migrate.append_only_upgrade(previous, system)
        if upgrade is None:
            return record(plan, "database-review")

    jobs = (*PLATFORM_JOBS, "range-db") if upgrade else PLATFORM_JOBS
    verify_release(plan, jobs)
    if system != previous:
        pin("range-previous", previous)
        if upgrade:
            if not range_migrate.apply(
                upgrade, begin=lambda: mark(plan, phase="migrating")
            ):
                return record(plan, "database-review")
            verify_release(plan, jobs)
        mark(plan, phase="switching", migrated=upgrade is not None)
        switch(system, "test")
        if not healthy(120):
            raise RuntimeError("Candidate failed health checks")
        switch(system, "boot")
    if current() != system or not healthy():
        raise RuntimeError("Active generation failed verification")
    pin("range-inputs", plan["inputs"])
    record(plan, "deployed")
    reopen()
    range_version.publish(plan["sha"], plan["tip"], plan["checked_at"])


def already_handled(last, sha, previous):
    if last is None or last["sha"] != sha:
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
    tip = release()
    checked_at = int(time.time())
    previous = current()
    last = json.loads(RECORD.read_text()) if RECORD.exists() else None
    deployed = None
    if last:
        if last["outcome"] == "deployed" and last["system"] == previous:
            deployed = last["sha"]
        elif last["outcome"] != "deployed" and last["previous"] == previous:
            deployed = last.get("previous_sha")
    range_version.publish(deployed, tip, checked_at)
    if already_handled(last, tip, previous):
        return
    tip_approved = approved(tip)
    if not tip_approved and deployed is None:
        print(f"Waiting for successful promotion of {tip}")
        return
    minimum = int(os.environ["RANGE_MIN_FREE_GIB"])
    if minimum <= 0 or shutil.disk_usage("/nix/store").free < minimum * 1024**3:
        raise RuntimeError(f"Expected at least {minimum} GiB free in the Nix store")
    # Do not keep closing admission during long evaluations. The probe under
    # maintenance still handles starts that raced with fetch and evaluation.
    if not probe("idle"):
        print("Range busy, deferring update without interrupting admission")
        return
    fetch(tip)
    sha = tip
    if not tip_approved:
        # Never go behind a deployed, quarantined or cooling-down release.
        for sha in ancestor_candidates(tip, last["sha"]):
            if not already_handled(last, sha, previous) and approved(sha):
                break
        else:
            print(f"Waiting for a newer successful promotion through {tip}")
            return
    print(f"Preparing {sha} (branch tip {tip})")
    drvs = evaluate(sha)
    plan = {
        "sha": sha,
        "tip": tip,
        "checked_at": checked_at,
        "previous_sha": deployed,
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
        verify_release(plan, PLATFORM_JOBS)
        record(plan, "deployed")
        range_version.publish(sha, plan["tip"], plan["checked_at"])
        return

    if cache_enabled():
        range_cache.restore(sha, plan["inputs"], os.environ["RANGE_CACHE_PUBLIC_KEY"])

    mark(plan, phase="draining")
    try:
        # A failed idle probe must abort the update, not authorize a build.
        if not wait_for(lambda: probe("idle"), 300, retry=()):
            print("Work still active, deferring update")
            return
        try:
            build(drvs)
        except subprocess.SubprocessError:
            record(plan, "build-failed")
            raise
        activate(plan)
    finally:
        # A migration may have committed. Leave its marker for the next run.
        if MARKER.exists() and plan["phase"] != "migrating":
            recover()


if __name__ == "__main__":
    main()
