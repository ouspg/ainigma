import importlib.util
import json
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO
from pathlib import Path
from unittest.mock import Mock, patch
from uuid import UUID

script = Path(__file__).resolve().parents[1] / "scripts" / "range-operator.py"
spec = importlib.util.spec_from_file_location("range_operator", script)
operator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(operator)

EMAIL = "operator@example.invalid"
PASSWORD = "operator-test-password"
USER = "42383b1c-50c0-47e8-9899-1662c30cefd5"
FACTOR = "61031994-1b62-4f43-87c0-3676f851fcc7"
CHALLENGE = "e436d09b-09ca-4fed-8a5f-26b4445784f7"
KEY = "AAABBBCCCDDDEEEEAAABBBCCCDDDEEEE"
VERIFIED = {"id": FACTOR, "factor_type": "totp", "status": "verified"}
EXISTS = (422, {"error_code": "email_exists"})
CREATE = "POST /auth/v1/admin/users"
LOGIN = "POST /auth/v1/token?grant_type=password"
ENROLL = "POST /auth/v1/factors"
VERIFY = f"{ENROLL}/{FACTOR}/verify"
LOGOUT = "POST /auth/v1/logout?scope=local"


class OperatorSetupTests(unittest.TestCase):
    def setUp(self):
        self.register = Mock()
        self.stdout = self.enterContext(redirect_stdout(StringIO()))
        self.stderr = self.enterContext(redirect_stderr(StringIO()))
        self.connect = self.enterContext(patch.object(operator, "HTTPConnection"))
        self.connect.return_value.request.side_effect = self.reply
        self.requests = {}
        self.user = {
            "id": USER,
            "email": EMAIL,
            "email_confirmed_at": "2026-12-21T00:00:00Z",
            "app_metadata": {"ainigma_range_operator": "range"},
        }
        verified = self.user | {"factors": [VERIFIED]}
        self.totp = {"secret": KEY}
        self.replies = {
            CREATE: (200, {"id": USER}),
            LOGIN: (200, {"access_token": "password", "user": self.user}),
            ENROLL: (200, {"id": FACTOR, "totp": self.totp}),
            f"{ENROLL}/{FACTOR}/challenge": (200, {"id": CHALLENGE}),
            VERIFY: (200, {"access_token": "mfa", "user": verified}),
            LOGOUT: (204, None),
        }

    def reply(self, method, url, body, headers):
        self.assertEqual(self.connect.call_args.args[0], "127.0.0.1:881")
        self.assertGreater(self.connect.call_args.kwargs["timeout"], 0)
        route = f"{method} {url}"
        self.assertEqual(headers["apikey"], "private" if route == CREATE else "public")
        self.assertNotIn(route, self.requests)
        self.requests[route] = json.loads(body), headers.get("Authorization")
        status, data = self.replies[route]
        response = BytesIO(json.dumps(data).encode() if data is not None else b"")
        response.status = status
        self.connect.return_value.getresponse.return_value = response

    def setup_operator(self, name="Range Operator"):
        auth = operator.auth_client("127.0.0.1:881", "public", "private")
        with (
            patch("builtins.input", side_effect=[name, EMAIL]),
            patch.object(
                operator, "getpass", side_effect=[PASSWORD, PASSWORD, "107502"]
            ),
        ):
            operator.setup(auth, "range", self.register)
        self.register.assert_called_once_with(UUID(USER), name)

    def assert_rejected(self, reason, token="password"):
        with self.assertRaisesRegex(SystemExit, reason):
            self.setup_operator()
        self.register.assert_not_called()
        self.assertEqual(self.requests[LOGOUT], ({}, f"Bearer {token}"))

    def test_new_operator_accepts_inline_qr_and_registers_auth_assigned_id(self):
        self.totp["qr_code"] = "x" * 400_000
        self.setup_operator()
        expected = {
            "email": EMAIL,
            "password": PASSWORD,
            "email_confirm": True,
            "app_metadata": {"ainigma_range_operator": "range"},
        }
        self.assertIn(VERIFY, self.requests)
        self.assertEqual(self.requests[CREATE], (expected, None))
        self.assertEqual(self.requests[LOGOUT], ({}, "Bearer mfa"))
        self.assertIn(KEY, self.stderr.getvalue())
        self.assertNotIn(KEY, self.stdout.getvalue())

    def test_other_create_errors_do_not_resume_setup(self):
        self.replies[CREATE] = (422, {"error_code": "weak_password"})
        with self.assertRaisesRegex(SystemExit, "HTTP 422"):
            self.setup_operator()
        self.assertEqual(list(self.requests), [CREATE])
        self.register.assert_not_called()

    def test_existing_account_requires_an_admin_set_operator_marker(self):
        self.replies[CREATE] = EXISTS
        self.user["user_metadata"] = self.user.pop("app_metadata")
        self.assert_rejected("unrelated or unconfirmed")
        self.assertEqual(self.requests.keys(), {CREATE, LOGIN, LOGOUT})

    def test_retry_uses_the_existing_verified_factor(self):
        self.replies[CREATE] = EXISTS
        self.user["factors"] = [VERIFIED]
        self.setup_operator()
        self.assertEqual(
            self.requests[VERIFY],
            ({"challenge_id": CHALLENGE, "code": "107502"}, "Bearer password"),
        )
        self.assertNotIn(ENROLL, self.requests)
        self.assertNotIn(KEY, self.stderr.getvalue())

    def test_interrupted_setup_replaces_only_its_unverified_factor(self):
        self.replies[CREATE] = EXISTS
        pending = "37736b59-852c-4921-a777-5f5aa5206d6c"
        delete = f"DELETE /auth/v1/factors/{pending}"
        self.replies[delete] = (200, {})
        incomplete = {
            "id": pending,
            "status": "unverified",
            "factor_type": "totp",
            "friendly_name": operator.FACTOR_NAME,
        }
        other = incomplete | {"id": USER, "friendly_name": "Other device"}
        self.user["factors"] = [incomplete, other]
        self.setup_operator()
        self.assertEqual(self.requests[delete], ({}, "Bearer password"))
        self.assertIn(ENROLL, self.requests)

    def test_failed_mfa_hides_response_and_blocks_registration(self):
        self.replies[VERIFY] = (422, {"msg": KEY})
        self.assert_rejected(r"^Supabase Auth request failed \(HTTP 422\)$")

    def test_failed_logout_blocks_registration(self):
        self.replies[LOGOUT] = (401, {})
        self.assert_rejected("HTTP 401", token="mfa")

    def test_oversized_enrollment_response_is_rejected(self):
        self.totp["qr_code"] = "x" * operator.MAX_RESPONSE
        self.assert_rejected("Oversized Auth response")

    def test_invalid_display_name_stops_before_auth(self):
        for invalid in ("   ", "a" * 101, "operator\x1b[0m"):
            with (
                self.subTest(name=invalid),
                self.assertRaisesRegex(SystemExit, "Display name"),
            ):
                self.setup_operator(name=invalid)
        self.connect.assert_not_called()
        self.register.assert_not_called()


if __name__ == "__main__":
    unittest.main()
