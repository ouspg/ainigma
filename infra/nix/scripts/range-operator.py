"""Provision an operator over a private SSH terminal on the Range database host."""

import json
import os
import re
import runpy
import stat
import sys
import warnings
from contextlib import closing
from getpass import GetPassWarning, getpass
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from uuid import UUID

PENDING = Path("/etc/ainigma-range-owner.pending")
SITE = Path("/etc/ainigma-range.env")
# GoTrue returns a QR code as an inline SVG even when using the setup key.
MAX_RESPONSE = 2 * 1024 * 1024
FACTOR_NAME = "Ainigma Range"


class AuthError(Exception):
    def __init__(self, status, code):
        super().__init__(f"Supabase Auth request failed (HTTP {status})")
        self.status = status
        self.code = code


class Auth:
    def __init__(self, gateway, publishable, secret):
        self.gateway = gateway
        self.publishable = publishable
        self.secret = secret

    def post(self, path, body, token=None):
        return self.request("POST", path, body, token)

    def request(self, method, path, body, token):
        # Connect directly to the pinned loopback gateway. Never follow redirects
        # or use a proxy. Only the admin create request gets a privileged key.
        headers = {
            "apikey": self.secret if path == "/admin/users" else self.publishable,
            "Content-Type": "application/json",
        }
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        with closing(HTTPConnection(self.gateway, timeout=10)) as client:
            client.request(method, "/auth/v1" + path, json.dumps(body), headers)
            response = client.getresponse()
            raw = response.read(MAX_RESPONSE + 1)
            if len(raw) > MAX_RESPONSE:
                sys.exit("Oversized Auth response")
            data = json.loads(raw) if raw else {}
            if not isinstance(data, dict):
                sys.exit("Invalid Auth response")
            if not 200 <= response.status < 300:
                raise AuthError(
                    response.status, data.get("error_code", data.get("code"))
                )
            return data


def verified_totp(user):
    verified = [f for f in user.get("factors", []) if f["status"] == "verified"]
    if not verified:
        return None
    if len(verified) != 1 or verified[0]["factor_type"] != "totp":
        sys.exit("Expected a single verified TOTP factor")
    return UUID(verified[0]["id"])


def challenge_input(auth, user, token):
    factor = verified_totp(user)
    if factor:
        return factor, getpass("Six-digit code: ")
    # A cancelled enrollment reserves its name. Only discard our incomplete
    # factor using the authenticated user's own session.
    for pending in user.get("factors", []):
        if (
            pending["status"] == "unverified"
            and pending["factor_type"] == "totp"
            and pending.get("friendly_name") == FACTOR_NAME
        ):
            auth.request("DELETE", f"/factors/{UUID(pending['id'])}", {}, token)
    enrolled = auth.post(
        "/factors", {"factor_type": "totp", "friendly_name": FACTOR_NAME}, token
    )
    factor = UUID(enrolled["id"])
    key = enrolled["totp"]["secret"]
    if not re.fullmatch(r"[A-Z2-7]{16,128}", key):
        sys.exit("Invalid TOTP enrollment key")
    # Keep the setup key off normal terminal scrollback.
    try:
        print(
            "\033[?1049h\033[HAdd this time-based key to your authenticator.",
            key,
            sep="\n",
            file=sys.stderr,
            flush=True,
        )
        return factor, getpass("Six-digit code: ")
    finally:
        print("\033[?1049l", end="", file=sys.stderr, flush=True)


def provision(auth, email, password, catalog="range", owner=None):
    credentials = {"email": email, "password": password}
    create = {
        **credentials,
        "email_confirm": True,
        "app_metadata": {"ainigma_range_operator": catalog},
    }
    if owner:
        create["id"] = str(owner)
    try:
        expected = UUID(auth.post("/admin/users", create)["id"])
        if owner and expected != owner:
            sys.exit("Auth did not assign the reserved catalog owner")
    except AuthError as error:
        if error.status != 422 or error.code != "email_exists":
            raise
        # Recover an interrupted enrollment only after authenticating the
        # original account. Only an administrator can set app_metadata.
        expected = owner

    session = auth.post("/token?grant_type=password", credentials)
    token = session["access_token"]
    try:
        user = session["user"]
        user_id = UUID(user["id"])
        if (
            (expected and user_id != expected)
            or user.get("email") != email
            or not user.get("email_confirmed_at")
            or user.get("app_metadata", {}).get("ainigma_range_operator") != catalog
        ):
            sys.exit("Refusing to provision an unrelated or unconfirmed account")

        factor, code = challenge_input(auth, user, token)
        if not re.fullmatch(r"[0-9]{6}", code):
            sys.exit("Expected a six-digit code")
        path = f"/factors/{factor}"
        challenge = UUID(auth.post(path + "/challenge", {}, token)["id"])
        grant = auth.post(
            path + "/verify", {"challenge_id": str(challenge), "code": code}, token
        )
        token = grant["access_token"]
        if (
            UUID(grant["user"]["id"]) != user_id
            or verified_totp(grant["user"]) != factor
        ):
            sys.exit("Auth did not verify the expected account and factor")
        return user_id
    finally:
        auth.post("/logout?scope=local", {}, token)


def pending_owner():
    site = SITE.lstat()
    if site.st_uid != 0 or site.st_mode != (stat.S_IFREG | 0o600):
        sys.exit("Expected a root-owned mode-0600 Range site file")
    try:
        marker = PENDING.lstat()
    except FileNotFoundError:
        return None
    if marker.st_uid != 0 or marker.st_mode != (stat.S_IFREG | 0o600):
        sys.exit("Expected a root-owned mode-0600 owner reservation")
    raw = PENDING.read_text()
    owner = UUID(raw.rstrip("\n"))
    settings = [
        s
        for s in SITE.read_text().splitlines()
        if re.match(r"\s*RANGE_CATALOG_OWNER\s*=", s)
    ]
    if (
        owner.version != 4
        or raw != f"{owner}\n"
        or settings != [f"RANGE_CATALOG_OWNER={owner}"]
    ):
        sys.exit("The reserved owner does not match the Range site configuration")
    return owner


def setup(auth, catalog, register):
    owner = pending_owner()
    if owner:
        print("This operator will own the Range model catalog.")
    email = input("Email: ").strip().lower()
    if len(email.encode()) > 254 or not re.fullmatch(r"[^@\s]+@[^@\s]+", email):
        sys.exit("Invalid email address")
    password = getpass("Password (at least 16 characters, at most 72 bytes): ")
    if len(password) < 16 or len(password.encode()) > 72:
        sys.exit("Invalid password length")
    if password != getpass("Confirm password: "):
        sys.exit("Passwords do not match")
    user_id = provision(auth, email, password, catalog, owner)
    if pending_owner() != owner:
        sys.exit("The catalog owner reservation changed during setup")
    register(user_id)
    if owner:
        PENDING.unlink()
    print(f"Registered Range operator {user_id}. Sign in with a fresh code.")


def main():
    if (
        len(sys.argv) != 1
        or os.geteuid() != 0
        or not all(stream.isatty() for stream in (sys.stdin, sys.stdout, sys.stderr))
    ):
        sys.exit("Run sudo ainigma-range-operator in a private interactive terminal")
    warnings.simplefilter("error", GetPassWarning)
    credentials = runpy.run_path(os.environ["RANGE_CREDENTIALS"])
    lines = Path(os.environ["SUPABASE_ENV"]).read_text().splitlines()
    setting = credentials["setting"]
    auth = Auth(
        os.environ["RANGE_AUTH_GATEWAY"],
        setting(lines, "SUPABASE_PUBLISHABLE_KEY", credentials["PUBLISHABLE"]),
        setting(lines, "SUPABASE_SECRET_KEY", r"sb_secret_[A-Za-z0-9_-]+"),
    )
    catalog = os.environ["RANGE_CATALOG"]
    database = credentials["Database"](
        "127.0.0.1", int(os.environ["RANGE_DATABASE_PORT"]), {"sslmode": "disable"}
    )

    def register(user_id):
        with credentials["admin_connection"](database, lines) as db:
            if db.execute(
                """
                select 1 from private.range_audit a
                where a.action = 'provision_operator' and a.resource_id = %s
                and not exists (
                  select from private.range_operators where user_id = a.resource_id for share
                )
                """,
                (user_id,),
            ).fetchone():
                sys.exit("Refusing to restore a removed operator")
            db.execute("set local role ainigma_maintenance")
            if db.execute(
                "select private.register_range_operator(%s, %s)", (user_id, catalog)
            ).fetchone() != (user_id,):
                sys.exit("Unexpected operator registration result")

    try:
        setup(auth, catalog, register)
    except credentials["psycopg"].Error:
        sys.exit(
            "Range registration failed. Check the database and operator entitlement."
        )


if __name__ == "__main__":
    try:
        main()
    except AuthError as error:
        sys.exit(str(error))
    except (EOFError, KeyboardInterrupt, GetPassWarning):
        sys.exit("Operator setup cancelled")
    except (OSError, HTTPException, ValueError, TypeError, KeyError, AttributeError):
        sys.exit(
            "Check the local Supabase services, site configuration and owner reservation"
        )
