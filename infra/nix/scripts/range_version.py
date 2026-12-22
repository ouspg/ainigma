"""Publish a best-effort public snapshot, independent of deployment recovery."""

import json

from range_release import COMMIT, STATE, positive_integer

VERSION = STATE / "public" / "range-version.json"


def is_commit(value):
    return isinstance(value, str) and COMMIT.fullmatch(value) is not None


def publish(deployed: str | None, latest: str, checked_at: int) -> None:
    if (
        (deployed is not None and not is_commit(deployed))
        or not is_commit(latest)
        or not positive_integer(checked_at)
    ):
        print("Skipping invalid Range version snapshot")
        return

    snapshot = {"deployed": deployed, "latest": latest, "checked_at": checked_at}
    # The controller holds the deployment lock and runs with umask 0077.
    # Only the complete, validated projection may be readable by Caddy.
    temporary = VERSION.with_suffix(".tmp")
    try:
        temporary.write_text(json.dumps(snapshot))
        temporary.chmod(0o644)
        temporary.replace(VERSION)
    except OSError as error:
        # A later poll refreshes the snapshot. Never block or roll back a release.
        print(f"Could not publish Range version ({type(error).__name__})")
