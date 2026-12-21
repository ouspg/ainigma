"""Advance the private catalog independently of the running NixOS generation."""

import json
import os
from pathlib import Path

import range_deploy as deploy
from range_release import COMMIT, approved, fetch_ref, git, release, run

REPO = Path(os.getenv("RANGE_CHALLENGE_ROOT", "/var/lib/ainigma/challenges"), ".git")
BUILDER = "ainigma-artifact-builder.service"


def current():
    # Fetch runs as root. The worker may read this store but must never
    # control the repository or its local Git configuration.
    for path in (REPO.parent, REPO, REPO / "config", REPO / "HEAD"):
        info = path.lstat()
        if (
            path.resolve(strict=True) != path
            or info.st_uid != os.geteuid()
            or info.st_mode & 0o022
        ):
            raise ValueError(f"Unsafe challenge repository path: {path}")
    if git(REPO, "rev-parse", "--is-bare-repository") != "true" or any(
        (REPO / name).exists()
        for name in ("shallow", "commondir", "objects/info/alternates")
    ):
        raise ValueError(
            "Expected a complete, self-contained bare challenge repository"
        )
    revision = git(REPO, "rev-parse", "--verify", "HEAD^{commit}")
    if not COMMIT.fullmatch(revision):
        raise ValueError("Invalid challenge HEAD")
    return revision


def switch(sha, previous):
    # Compare-and-swap is atomic, including when the original HEAD is symbolic.
    if sha != previous:
        git(REPO, "update-ref", "--no-deref", "HEAD", sha, previous)
    run("systemctl", "restart", BUILDER, timeout=90)


def registered(sha):
    return deploy.probe(f"catalog {sha}")


def recover(plan):
    previous, sha = plan["previous"], plan["sha"]
    if not all(COMMIT.fullmatch(value) for value in (previous, sha)):
        raise ValueError("Invalid challenge recovery record")
    head = current()
    if head not in (previous, sha):
        raise RuntimeError("Unexpected challenge HEAD during recovery")
    if plan["step"] == "activating":
        # HEAD itself tells us whether the atomic move took place. Record a
        # rollback before moving it back, so a crash cannot hide a pending restart.
        if head == previous:
            return deploy.reopen()
        deploy.mark(plan, step="restoring")
    if plan["step"] == "restoring":
        if not deploy.probe("idle"):
            raise RuntimeError(
                "Waiting for idle host before restoring the challenge catalog"
            )
        switch(previous, head)
        deploy.mark(plan, step="restored")
    elif plan["step"] != "restored" or head != previous:
        raise RuntimeError("Unexpected challenge HEAD during recovery")
    # A heartbeat from before the switch can still name the previous SHA.
    if not deploy.wait_for(
        lambda: deploy.workers_ready((BUILDER,)) and registered(previous), 120
    ):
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
    # Stage objects without moving the builder's HEAD or materializing files.
    fetch_ref(REPO, "main", "refs/ainigma/candidate", sha, "--no-auto-maintenance")
    if git(REPO, "merge-base", previous, sha) != previous:
        raise ValueError("Challenge history is not a fast-forward")
    if not deploy.probe("idle") or release("main") != sha or not verified(sha):
        return
    # Confirm the existing catalog and probe protocol before closing admission.
    if not registered(previous):
        raise RuntimeError("Cannot verify the active challenge catalog")
    # A manual update can move HEAD while the builder still reports the old catalog.
    if current() != previous:
        raise RuntimeError("Challenge HEAD changed during update")
    plan = {"phase": "challenges", "previous": previous, "sha": sha}
    deploy.mark(plan, step="activating")
    # The second probe waits for admissions that raced the marker.
    try:
        if not deploy.probe("idle"):
            return deploy.reopen()
        switch(sha, previous)
        if not deploy.wait_for(lambda: registered(sha), 120):
            raise RuntimeError(f"Builder did not register challenge catalog {sha}")
    except Exception:
        recover(plan)
        raise
    deploy.reopen()
    print(f"Activated challenge catalog {sha}")


if __name__ == "__main__":
    main()
