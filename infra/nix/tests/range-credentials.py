"""Run with ./ainigma dev build nix checks.x86_64-linux.range-credentials."""

import importlib.util
import os
import secrets
import subprocess
import sys
import uuid
from pathlib import Path

import psycopg
from psycopg import sql

script = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("mod", script)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
root = Path(os.environ["CREDENTIALS_DIRECTORY"])
runtime = Path(os.environ["RUNTIME_DIRECTORY"])
port = int(os.environ["RANGE_DATABASE_PORT"])
admin = secrets.token_hex(16)
(root / "supabase.env").write_text(f"POSTGRES_PASSWORD={admin}\n")
db = m.Database("127.0.0.1", port, {"sslmode": "disable"})
lines = []
with psycopg.connect("") as pg:
    pg.execute(
        sql.SQL("create role supabase_admin login password {}").format(
            sql.Literal(admin)
        )
    )
    pg.execute("create schema vault")
    for s in m.SERVICES.values():
        password = secrets.token_hex()
        pg.execute(
            sql.SQL("create role {} nologin noinherit").format(
                sql.Identifier(s.capability)
            )
        )
        pg.execute(
            sql.SQL("create role {} login noinherit password {}").format(
                sql.Identifier(s.login), sql.Literal(password)
            )
        )
        pg.execute(
            sql.SQL("grant {} to {} with inherit {}, set {}").format(
                sql.Identifier(s.capability),
                sql.Identifier(s.login),
                s != m.API,
                s == m.API,
            )
        )
        lines.append(f"{s.url_key}={db.url(s.login, password)}")
    pg.execute("alter role ainigma_range_api_login set log_parameter_max_length = 0")
    pg.execute(
        "alter role ainigma_range_api_login set log_parameter_max_length_on_error = 0"
    )
lines.extend(
    [
        "RANGE_PUBLISHABLE_KEY=sb_publishable_a-zA-Z075a_",
        "FLAG_SALT=" + secrets.token_hex(),
        "PEPPER_KEY_ID=" + str(uuid.uuid4()),
    ]
)
(root / "range.env").write_text("\n".join(lines) + "\n")
os.environ["RANGE_IDLE_SQL"] = str(root / "idle.sql")
os.environ["RANGE_HEALTH_SQL"] = str(root / "health.sql")
os.environ["RANGE_CATALOG_SQL"] = str(root / "catalog.sql")


def run_probe(command, expected):
    p = subprocess.run(
        [sys.executable, script, "probe"],
        input=command,
        capture_output=True,
        check=False,
        timeout=10,
    )
    if expected is None:
        assert p.returncode and not p.stdout, (p.returncode, p.stdout, p.stderr)
    else:
        assert p.returncode == 0 and p.stdout == expected and not p.stderr, (
            p.returncode,
            p.stdout,
            p.stderr,
        )


(root / "idle.sql").write_text(
    "set local statement_timeout = '2s'; select false; select current_setting('transaction_read_only') = 'on';"
)
(root / "health.sql").write_text("select true; select false;")
(root / "catalog.sql").write_text(
    "set transaction read only; select {revision} = repeat('a', 40);"
)
run_probe(b"idle\n", b"yes\n")
run_probe(b"health\n", b"no\n")
catalog = b"catalog " + b"a" * 40
run_probe(catalog + b"\n", b"yes\n")
run_probe(b"catalog " + b"b" * 40 + b"\n", b"no\n")
for bad in (
    b"idle",
    b"idle\nextra",
    b"HEALTH\n",
    b"",
    b" arbitrary SQL\n",
    catalog,
    catalog + b"\nextra",
    catalog + b"\n\n",
    catalog + b"\r\n",
    catalog[:-1] + b"\n",
    catalog + b"a\n",
    catalog[:-1] + b"A\n",
    catalog[:-1] + b"g\n",
    catalog[:-1] + b"'\n",
    catalog + b"\n" + b"x" * 128,
):
    run_probe(bad, None)
for bad in (
    "select true, false",
    "select 1",
    "select true where false",
    "select null::boolean",
    "select true union all select false",
    "select 10/0",
    "create table no_writes()",
):
    (root / "idle.sql").write_text(bad)
    run_probe(b"idle\n", None)
print("Read-only probes, restricted input and exact boolean results verified")
for bad in (
    lines + [lines[0]],
    lines[1:],
    ["POSTGRES_PASSWORD=foo", *lines[1:]],
    [lines[0].replace("127.0.0.1", "otherhost"), *lines[1:]],
    [lines[0].replace("sslmode=disable", "sslmode=require"), *lines[1:]],
    [lines[0].replace("ainigma_range_api_login", "postgres"), *lines[1:]],
):
    try:
        m.remote_credentials(bad)
        raise AssertionError("unsafe credential accepted")
    except SystemExit:
        pass
print(
    "Credential boundary rejected incomplete, duplicate, foreign and privileged fields"
)
m.TRUST_STORE = str(root / "pg/server.crt")
os.environ["RANGE_DATABASE_HOST"] = "127.0.0.1"
try:
    m.main("remote")
    raise AssertionError("wrong certificate hostname accepted")
except psycopg.Error:
    pass
assert not list(runtime.iterdir())
os.environ["RANGE_DATABASE_HOST"] = "localhost"
m.main("remote")
assert len(list(runtime.iterdir())) == 4
for name, service in m.SERVICES.items():
    path = runtime / f"{name}.env"
    assert path.stat().st_mode & 0o777 == 0o400
    url = path.read_text().splitlines()[0].split("=", 1)[1]
    assert "sslmode=verify-full" in url and "sslrootcert=" in url
    with psycopg.connect(url, connect_timeout=3) as client:
        assert client.execute(
            "select session_user, ssl from pg_stat_ssl where pid=pg_backend_pid()"
        ).fetchone() == (service.login, True)
    path.unlink()
print("All four scoped URLs verified against a disposable TLS PostgreSQL cluster")
with psycopg.connect("") as pg:
    pg.execute("grant pg_read_all_data to ainigma_range_ingress")
try:
    m.main("remote")
    raise AssertionError("unsafe grant accepted")
except SystemExit as exc:
    assert "unsafe range login" in str(exc)
assert not list(runtime.iterdir())
print("Additional membership prevented all credential delivery")
