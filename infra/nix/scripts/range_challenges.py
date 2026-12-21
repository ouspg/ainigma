"""Advance the private catalog independently of the running NixOS generation."""

import json
import os
import re
import subprocess
from pathlib import Path

import range_deploy as deploy
from range_release import REMOTE, approved, git_environment, release, run

SOURCE = Path(os.environ.get("RANGE_CHALLENGE_ROOT", "/var/lib/ainigma/challenges"))
BUILDER = "ainigma-artifact-builder.service"


def git(*args, **kwargs):
    return run(
        "git",
        "--no-replace-objects",
        "--git-dir",
        SOURCE / ".git",
        "-c",
        "core.hooksPath=/dev/null",
        "-c",
        "core.fsync=committed",
        *args,
        **kwargs,
    )


def current():
    # Fetch runs as root. The worker may read this store but must never
    # control the repository or its local Git configuration.
    repo = SOURCE / ".git"
    for path in (SOURCE, repo, repo / "config", repo / "HEAD"):
        info = path.lstat()
        if (
            path.resolve(strict=True) != path
            or info.st_uid != os.geteuid()
            or info.st_mode & 0o022
        ):
            raise ValueError(f"Unsafe challenge repository path: {path}")
    if git("rev-parse", "--is-bare-repository") != "true" or any(
        (repo / name).exists()
        for name in ("shallow", "commondir", "objects/info/alternates")
    ):
        raise ValueError(
            "Expected a complete, self-contained bare challenge repository"
        )
    revision = git("rev-parse", "--verify", "HEAD^{commit}")
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError("Invalid challenge HEAD")
    return revision


def fetch(sha):
    # Stage objects without moving the builder's HEAD or materializing files.
    ref = "refs/ainigma/candidate"
    git(
        "-c",
        "http.followRedirects=false",
        "-c",
        "fetch.fsckObjects=true",
        "fetch",
        "--no-tags",
        "--no-recurse-submodules",
        "--no-auto-maintenance",
        "--no-write-fetch-head",
        REMOTE,
        f"refs/heads/main:{ref}",
        env=git_environment(),
        timeout=300,
    )
    if git("rev-parse", "--verify", ref) != sha:
        raise ValueError("Challenge main changed during fetch")
    try:
        git("merge-base", "--is-ancestor", "HEAD", sha)
    except subprocess.CalledProcessError as error:
        if error.returncode == 1:
            raise ValueError("Challenge history is not a fast-forward") from error
        raise


def switch(sha, previous):
    # Compare-and-swap is atomic, including when the original HEAD is symbolic.
    if sha != previous:
        git("update-ref", "--no-deref", "HEAD", sha, previous)
    run("systemctl", "restart", BUILDER, timeout=90)


def registered(sha, *, restoring=False):
    def ready():
        try:
            # The last heartbeat before the switch may still name the old SHA.
            if restoring and not deploy.workers_ready((BUILDER,)):
                return False
            return deploy.probe(f"catalog {sha}")
        except (subprocess.SubprocessError, OSError) as error:
            print(f"Catalog probe failed ({type(error).__name__}), retrying")
            return False

    return deploy.wait_for(ready, 120)


def recover(plan):
    previous, sha = plan["previous"], plan["sha"]
    if not all(re.fullmatch("[0-9a-f]{40}", value) for value in (previous, sha)):
        raise ValueError("Invalid challenge recovery record")
    head = current()
    if head not in (previous, sha):
        raise RuntimeError("Unexpected challenge HEAD during recovery")
    if plan["step"] == "activating":
        # HEAD itself tells us whether the atomic move took place. Record a
        # rollback before moving it back, so a crash cannot hide a pending restart.
        if head == previous:
            deploy.reopen()
            return
        plan["step"] = "restoring"
        deploy.write(deploy.MARKER, json.dumps(plan))
    if plan["step"] == "restoring":
        if not deploy.probe("idle"):
            raise RuntimeError(
                "Waiting for idle host before restoring the challenge catalog"
            )
        switch(previous, head)
        plan["step"] = "restored"
        deploy.write(deploy.MARKER, json.dumps(plan))
    elif plan["step"] != "restored" or head != previous:
        raise RuntimeError("Unexpected challenge HEAD during recovery")
    if not registered(previous, restoring=True):
        raise RuntimeError("Previous catalog unhealthy, admission remains closed")
    deploy.write(deploy.STATE / "rejected-challenges", sha)
    deploy.reopen()
    print(f"Restored challenge catalog {previous} after rejecting {sha}")


def verified(sha):
    return approved(sha, branch="main", workflow="challenges.yml", required=("verify",))


def main():
    # Both deployment units hold the same exclusive lock. Only the owner of
    # a durable maintenance marker can recover it, including after a reboot.
    if deploy.MARKER.exists():
        plan = json.loads(deploy.MARKER.read_text())
        if plan["phase"] == "challenges":
            recover(plan)
        return
    previous = current()
    sha = release("main")
    rejected = deploy.STATE / "rejected-challenges"
    if sha == previous or (rejected.exists() and rejected.read_text() == sha):
        return
    if not verified(sha):
        print(f"Waiting for challenge verification of {sha}")
        return
    fetch(sha)
    if not deploy.probe("idle") or release("main") != sha or not verified(sha):
        return
    # Confirm the existing catalog and probe protocol before closing admission.
    if not deploy.probe(f"catalog {previous}"):
        raise RuntimeError("Cannot verify the active challenge catalog")
    plan = {
        "phase": "challenges",
        "step": "activating",
        "previous": previous,
        "sha": sha,
    }
    deploy.write(deploy.MARKER, json.dumps(plan))
    # The second probe waits for admissions that raced the marker.
    try:
        if not deploy.probe("idle"):
            deploy.reopen()
            return
        switch(sha, previous)
        if not registered(sha):
            raise RuntimeError(f"Builder did not register challenge catalog {sha}")
    except Exception:
        recover(plan)
        raise
    deploy.reopen()
    print(f"Activated challenge catalog {sha}")


if __name__ == "__main__":
    main()
