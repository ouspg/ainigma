"""Apply reviewed, backwards-compatible additions to local Range Supabase."""

import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

from range_release import run

BOOTSTRAP = Path("/run/ainigma-range-bootstrap/supabase.env")
DATABASE = "postgresql://{}@127.0.0.1:5432/postgres?sslmode=disable"


def manifest(system):
    return json.loads((Path(system) / "etc/ainigma/range-database.json").read_text())


def automatic(previous, system):
    if os.environ.get("RANGE_PROBE_HOST"):
        return False
    try:
        old, new = manifest(previous), manifest(system)
    except FileNotFoundError:
        return False
    before, after = sorted(old["files"]), sorted(new["files"])
    added = after[len(before) :]
    return (
        old["host"] == new["host"]
        and bool(before and added)
        and before == after[: len(before)]
        and all(old["files"][name] == new["files"][name] for name in before)
        and all(re.fullmatch(r"[0-9]{14}_[a-zA-Z0-9_]+\.sql", name) for name in after)
        and len({name[:14] for name in after}) == len(after)
        and set(added).issubset(new["automatic"])
    )


def apply(previous, system, *, begin):
    target = Path(system) / "etc/ainigma"
    before = sorted(manifest(previous)["files"])
    after = sorted(manifest(system)["files"])
    # systemd removes the private tmpfs directory even on forced termination.
    with tempfile.TemporaryDirectory(dir=os.environ["RUNTIME_DIRECTORY"]) as tmp:
        password_file = Path(tmp) / "pgpass"
        (password,) = re.findall(
            r"^POSTGRES_PASSWORD=([A-Za-z0-9_./+=~-]{24,128})$",
            BOOTSTRAP.read_text(),
            re.MULTILINE,
        )
        password_file.touch(mode=0o600)
        password_file.write_text(f"127.0.0.1:5432:postgres:*:{password}\n")
        env = {
            "PATH": os.environ["PATH"],
            "HOME": tmp,
            "PGPASSFILE": str(password_file),
            "PGCONNECT_TIMEOUT": "5",
            "PGREQUIREAUTH": "scram-sha-256",
            "PGOPTIONS": "-c lock_timeout=5000 -c statement_timeout=60000",
        }

        def owner(*args):
            return run(
                "psql",
                "-XwqtA",
                "-v",
                "ON_ERROR_STOP=1",
                "--dbname",
                DATABASE.format("supabase_admin"),
                *args,
                timeout=70,
                env=env,
                stderr=subprocess.DEVNULL,
            )

        def history():
            return owner(
                "-c",
                "select version || '_' || name || '.sql' "
                "from supabase_migrations.schema_migrations order by version",
            ).splitlines()

        if begin is None:
            if history() not in (before, after):
                raise RuntimeError("Partial migration history, manual repair required")
        else:
            if history() != before:
                print("Database history differs from the active release")
                return False
            project = Path(tmp) / "supabase"
            project.mkdir()
            (project / "migrations").symlink_to(target / "range-migrations")
            begin()
            print("Applying", *after[len(before) :])
            run(
                "supabase",
                "--workdir",
                tmp,
                "db",
                "push",
                "--remote=" + DATABASE.format("postgres"),
                "--skip-vault",
                "--yes",
                timeout=600,
                env=env,
                stderr=subprocess.DEVNULL,
            )
            if history() != after:
                raise RuntimeError("Unexpected history after Supabase db push")
        print("Reconciling Vault access")
        owner("-f", target / "range-vault.sql")
        return True


def migrate(previous, system, begin):
    return apply(previous, system, begin=begin)


def reconcile(previous, system):
    apply(previous, system, begin=None)
