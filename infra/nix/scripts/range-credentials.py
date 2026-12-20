"""Register on the database host. Deliver scoped range credentials on the application host."""

import os
import re
import sys
from pathlib import Path
from typing import NamedTuple
from urllib.parse import urlencode, urlsplit

import psycopg
from psycopg import sql


class Service(NamedTuple):
    login: str
    capability: str
    url_key: str

    @property
    def secret(self):
        return f"{self.login}-password"


API = Service("ainigma_range_api_login", "ainigma_range_api", "RANGE_DATABASE_URL")
SANDBOX = Service(
    "ainigma_range_sandbox",
    "ainigma_instance_worker",
    "AINIGMA_SANDBOX_WORKER_DATABASE_URL",
)
INGRESS = Service(
    "ainigma_range_ingress", "ainigma_ingress", "AINIGMA_INGRESS_DATABASE_URL"
)
BUILDER = Service("ainigma_range_builder", "ainigma_artifact_builder", "DATABASE_URL")
SERVICES = {"api": API, "sandbox": SANDBOX, "ingress": INGRESS, "builder": BUILDER}
SALT = "ainigma-range-builder-salt"
PEPPER = "ainigma-range-verifier-pepper"
PUBLISHABLE = r"sb_publishable_[A-Za-z0-9_-]+"
TRUST_STORE = "/etc/ssl/certs/ca-certificates.crt"


class Database(NamedTuple):
    host: str
    port: int
    tls: dict[str, str]

    def connect(self, user, password):
        return psycopg.connect(
            host=self.host,
            port=self.port,
            dbname="postgres",
            user=user,
            password=password,
            **self.tls,
            connect_timeout=5,
            require_auth="scram-sha-256",
            options="-c search_path=pg_catalog -c statement_timeout=10000 -c lock_timeout=3000",
        )

    def url(self, login, password):
        query = urlencode(self.tls, safe="/")
        return (
            f"postgresql://{login}:{password}@{self.host}:{self.port}/postgres?{query}"
        )


class Registration(NamedTuple):
    catalog: str
    ingress_uid: int
    sandbox_uid: int
    socket: str


def setting(lines, key, pattern):
    values = [
        line.removeprefix(key + "=") for line in lines if line.startswith(key + "=")
    ]
    if len(values) != 1 or not re.fullmatch(pattern, values[0]):
        sys.exit(f"Expected one unquoted {key} in the credential")
    return values[0]


def create_secret(db, name):
    # This Vault version initially inserts the argument to create_secret in clear.
    # Generate the actual value inside update_secret, which encrypts before storage.
    (secret_id,) = db.execute(
        "select vault.create_secret('pending', %s)", (name,)
    ).fetchone()
    db.execute(
        "select vault.update_secret(%s, encode(extensions.gen_random_bytes(32), 'hex'))",
        (secret_id,),
    )
    return secret_id


def secret(db, name):
    row = db.execute(
        "select decrypted_secret from vault.decrypted_secrets where name = %s", (name,)
    ).fetchone()
    if not row or not re.fullmatch("[0-9a-f]{64}", row[0] or ""):
        sys.exit(f"Missing or invalid Vault secret {name}")
    return row[0]


def register(db, scope):
    db.execute(
        "select pg_advisory_xact_lock(hashtextextended('ainigma-range-register', 0))"
    )
    # Any previous identity makes this a verification-only retry. Never restore
    # a revoked grant, replace a password, or change existing registration scope.
    logins = [service.login for service in SERVICES.values()]
    if db.execute(
        """
        select 1 from pg_roles where rolname = any(%s)
        union all select 1 from private.worker_hosts where database_login_role = any(%s)
        union all select 1 from private.ingress_hosts where database_login_role = any(%s)
        union all select 1 from private.range_provider_owners where database_login_role = %s
        limit 1
        """,
        (logins, logins, logins, API.login),
    ).fetchone():
        return

    for service in SERVICES.values():
        create_secret(db, service.secret)
        # PostgreSQL utility statements do not accept bind parameters. Supply
        # only libpq's SCRAM verifier to CREATE ROLE, never the clear password.
        verifier = db.pgconn.encrypt_password(
            secret(db, service.secret).encode(),
            service.login.encode(),
            b"scram-sha-256",
        ).decode()
        login = sql.Identifier(service.login)
        db.execute(
            sql.SQL("create role {} login noinherit password {}").format(
                login, sql.Literal(verifier)
            )
        )
        db.execute(
            sql.SQL("grant {} to {} with inherit {}, set {}").format(
                sql.Identifier(service.capability),
                login,
                service != API,
                service == API,
            )
        )
        db.execute(sql.SQL("grant connect on database postgres to {}").format(login))

    db.execute(
        sql.SQL("alter role {} set log_parameter_max_length = 0").format(
            sql.Identifier(API.login)
        )
    )
    db.execute(
        sql.SQL("alter role {} set log_parameter_max_length_on_error = 0").format(
            sql.Identifier(API.login)
        )
    )
    create_secret(db, SALT)
    db.execute(
        "select private.register_task_verifier_pepper(%s)", (create_secret(db, PEPPER),)
    )
    (sandbox,) = db.execute(
        """
        select private.register_managed_worker_host(gen_random_uuid(), %s, 'range-sandbox', %s)
        """,
        (SANDBOX.login, scope.catalog),
    ).fetchone()
    (builder,) = db.execute(
        """
        select private.register_worker_host(gen_random_uuid(), %s, 'artifact_builder', 'range-builder')
        """,
        (BUILDER.login,),
    ).fetchone()
    db.execute(
        "select private.register_worker_task_support(%s, 'instance')", (sandbox,)
    )
    db.execute(
        """
        select private.register_worker_task_support(
          %s, 'instance', '{}', jsonb_build_object('source_catalog', %s::text))
        """,
        (builder, scope.catalog),
    )
    (ingress,) = db.execute(
        """
        select private.register_ingress_host(gen_random_uuid(), %s, 'range-ingress', %s)
        """,
        (INGRESS.login, scope.ingress_uid),
    ).fetchone()
    (endpoint,) = db.execute(
        """
        select private.register_worker_ingress_endpoint(
          gen_random_uuid(), %s, gen_random_uuid(), 'local_unix', %s, %s, p_enabled => true)
        """,
        (sandbox, scope.socket, scope.sandbox_uid),
    ).fetchone()
    db.execute(
        "select private.bind_ingress_worker_endpoint(%s, %s)", (ingress, endpoint)
    )


def verify_logins(db):
    for service in SERVICES.values():
        if not db.execute(
            """
            select 1 from pg_roles r
            join pg_auth_members m on m.member = r.oid
            join pg_roles c on c.oid = m.roleid
            where r.rolname = %s and c.rolname = %s and r.rolcanlogin and not c.rolcanlogin
              and not (r.rolinherit or r.rolsuper or r.rolcreaterole or r.rolcreatedb
                       or r.rolreplication or r.rolbypassrls or m.admin_option)
              and not (c.rolinherit or c.rolsuper or c.rolcreaterole or c.rolcreatedb
                       or c.rolreplication or c.rolbypassrls)
              and m.inherit_option = %s and m.set_option = %s
              and not exists (select from pg_auth_members other
                              where other.member in (r.oid, c.oid) and other.oid <> m.oid)
            """,
            (service.login, service.capability, service != API, service == API),
        ).fetchone():
            sys.exit(f"Missing or unsafe range login {service.login}")


def verify_registration(db, scope):
    if not db.execute(
        """
        select 1 from private.worker_hosts w
        join private.managed_worker_hosts m using (worker_host_id)
        join private.worker_task_support s using (worker_host_id)
        join private.worker_ingress_endpoints e using (worker_host_id)
        join private.ingress_allowed_worker_endpoints a using (endpoint_id)
        join private.ingress_hosts i using (ingress_host_id)
        where w.database_login_role = %s and w.status = 'active' and m.track_key = %s
          and s.task_backend = 'instance' and s.labels = '{}' and s.capabilities = '{}'
          and e.enabled and e.transport = 'local_unix' and e.unix_socket_path = %s and e.expected_peer_uid = %s
          and i.database_login_role = %s and i.status = 'active' and i.expected_peer_uid = %s
          and exists (
            select from private.worker_hosts b join private.worker_task_support bs using (worker_host_id)
            where b.database_login_role = %s and b.worker_kind = 'artifact_builder' and b.status = 'active'
              and bs.task_backend = 'instance' and bs.capabilities = '{}'
              and bs.labels = jsonb_build_object('source_catalog', %s::text))
        """,
        (
            SANDBOX.login,
            scope.catalog,
            scope.socket,
            scope.sandbox_uid,
            INGRESS.login,
            scope.ingress_uid,
            BUILDER.login,
            scope.catalog,
        ),
    ).fetchone():
        sys.exit("Missing, disabled, or inconsistent range worker registration")

    pepper = db.execute(
        """
        select p.pepper_key_id from private.task_verifier_peppers p
        join vault.decrypted_secrets s on p.vault_secret_id = s.id
        where s.name = %s and p.status = 'active' and s.decrypted_secret ~ '^[0-9a-f]{64}$'
        """,
        (PEPPER,),
    ).fetchone()
    if not pepper:
        sys.exit("Missing or inactive range verifier pepper")
    return pepper[0]


def verify_vault_access(db):
    if db.execute("""
        select 1 from pg_roles where has_schema_privilege(oid, 'vault', 'USAGE')
          and (rolname in ('anon', 'authenticated', 'service_role')
               or (starts_with(rolname, 'ainigma_') and rolname <> 'ainigma_function_owner'))
        """).fetchone():
        sys.exit(
            "Unsafe Vault grants. Reconcile supabase/vault_access.sql as the Vault owner"
        )


def admin_connection(database, lines):
    password = setting(lines, "POSTGRES_PASSWORD", r"[A-Za-z0-9_./+=~-]{24,128}")
    return database.connect("supabase_admin", password)


def probe(database, lines):
    # Read past the longest valid request to reject trailing bytes. Only
    # packaged queries are callable over the forced SSH command.
    command = sys.stdin.buffer.read(64)
    source = {b"idle\n": "RANGE_IDLE_SQL", b"health\n": "RANGE_HEALTH_SQL"}.get(command)
    if source is not None:
        query = Path(os.environ[source]).read_text()
    elif match := re.fullmatch(rb"catalog ([0-9a-f]{40})\n", command):
        # Like the other probes, this script also sets transaction limits.
        # PostgreSQL cannot bind parameters in a multi-statement query.
        query = sql.SQL(Path(os.environ["RANGE_CATALOG_SQL"]).read_text()).format(
            revision=sql.Literal(match[1].decode("ascii"))
        )
    else:
        sys.exit("Unknown range probe")
    with admin_connection(database, lines) as db:
        db.read_only = True
        cursor = db.execute(query)
        while cursor.nextset():
            pass
        rows = cursor.fetchmany(2)
        if len(rows) != 1 or len(rows[0]) != 1 or type(rows[0][0]) is not bool:
            sys.exit("Expected a single boolean probe result")
        result = rows[0][0]
    print("yes" if result else "no")


def checked_credentials(key, salt, pepper, passwords):
    if len({salt, *passwords.values()}) != len(SERVICES) + 1:
        sys.exit("Range credentials must be distinct")
    return key, salt, pepper, passwords


def local_credentials(database, lines, action):
    scope = Registration(
        os.environ["RANGE_CATALOG"],
        int(os.environ["RANGE_INGRESS_UID"]),
        int(os.environ["RANGE_SANDBOX_UID"]),
        os.environ["RANGE_WORKER_SOCKET"],
    )
    key = setting(lines, "SUPABASE_PUBLISHABLE_KEY", PUBLISHABLE)
    with admin_connection(database, lines) as db:
        if action == "load":
            db.read_only = True
            db.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        verify_vault_access(db)
        if action == "register":
            register(db, scope)
        verify_logins(db)
        pepper = verify_registration(db, scope)
        salt = secret(db, SALT)
        passwords = {
            name: secret(db, service.secret) for name, service in SERVICES.items()
        }
        return checked_credentials(key, salt, pepper, passwords)


def remote_credentials(lines):
    # The DB host exports its four verified service files together. Never
    # forward a supplied URL, arbitrary environment settings or admin secrets.
    if len(lines) != len(SERVICES) + 3:
        sys.exit("Expected only the four range service environments")
    key = setting(lines, "RANGE_PUBLISHABLE_KEY", PUBLISHABLE)
    salt = setting(lines, "FLAG_SALT", r"[0-9a-f]{64}")
    pepper = setting(
        lines, "PEPPER_KEY_ID", r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"
    )
    passwords = {}
    for name, service in SERVICES.items():
        pattern = rf"postgresql://{service.login}:[0-9a-f]{{64}}@127[.]0[.]0[.]1:[0-9]{{1,5}}/postgres[?]sslmode=disable"
        passwords[name] = urlsplit(setting(lines, service.url_key, pattern)).password
    return checked_credentials(key, salt, pepper, passwords)


def main(action):
    credentials = Path(os.environ["CREDENTIALS_DIRECTORY"])
    port = int(os.environ["RANGE_DATABASE_PORT"])
    if action in ("register", "load", "probe"):
        database = Database("127.0.0.1", port, {"sslmode": "disable"})
        lines = (credentials / "supabase.env").read_text().splitlines()
        if action == "probe":
            return probe(database, lines)
        key, salt, pepper, passwords = local_credentials(database, lines, action)
    elif action == "remote":
        database = Database(
            os.environ["RANGE_DATABASE_HOST"],
            port,
            {"sslmode": "verify-full", "sslrootcert": TRUST_STORE},
        )
        key, salt, pepper, passwords = remote_credentials(
            (credentials / "range.env").read_text().splitlines()
        )
    else:
        sys.exit("Expected register, load, probe or remote")

    # Authenticate after commit and before writing any file. SQL diagnostics
    # must not record bound provider credentials on the API's connections.
    files = {}
    for name, service in SERVICES.items():
        password = passwords[name]
        with database.connect(service.login, password) as client:
            if service == API:
                if action == "remote":
                    verify_logins(client)
                    verify_vault_access(client)
                client.execute("set role ainigma_range_api")
                if client.execute("""
                    select current_setting('log_parameter_max_length'),
                           current_setting('log_parameter_max_length_on_error')
                    """).fetchone() != ("0", "0"):
                    sys.exit("Unsafe API parameter logging settings")
        files[name] = f"{service.url_key}={database.url(service.login, password)}\n"
    files["api"] += f"RANGE_PUBLISHABLE_KEY={key}\n"
    files["builder"] += f"FLAG_SALT={salt}\nPEPPER_KEY_ID={pepper}\n"
    if action != "register":
        for name, contents in files.items():
            path = Path(os.environ["RUNTIME_DIRECTORY"]) / f"{name}.env"
            with path.open("x") as output:
                output.write(contents)
                os.fchmod(output.fileno(), 0o400)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except psycopg.Error as error:
        # Never copy SQL context, connection strings or server diagnostics into the journal.
        sys.exit(
            f"Range credential operation failed (SQLSTATE {error.sqlstate or 'connection error'})"
        )
