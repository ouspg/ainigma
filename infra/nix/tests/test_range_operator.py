import importlib.util
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import Mock, call, patch
from uuid import UUID

script = Path(__file__).resolve().parents[1] / "scripts" / "range-operator.py"
spec = importlib.util.spec_from_file_location("range_operator", script)
operator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(operator)

EMAIL = "operator@example.invalid"
DISPLAY_NAME = "Range Operator"
PASSWORD = "operator-test-password"
USER = "42383b1c-50c0-47e8-9899-1662c30cefd5"
FACTOR = "61031994-1b62-4f43-87c0-3676f851fcc7"
CHALLENGE = "e436d09b-09ca-4fed-8a5f-26b4445784f7"
CODE = "107502"
TOTP_SECRET = "AAABBBCCCDDDEEEEAAABBBCCCDDDEEEE"
SESSION = "test-password-session"
MFA_SESSION = "test-mfa-session"


class OperatorProvisioningTests(unittest.TestCase):
    def setUp(self):
        self.auth = Mock(spec=operator.Auth)
        self.stdout = self.enterContext(redirect_stdout(StringIO()))
        self.stderr = self.enterContext(redirect_stderr(StringIO()))
        self.prompt = self.enterContext(
            patch.object(operator, "getpass", return_value=CODE)
        )
        self.user = {
            "id": USER,
            "email": EMAIL,
            "email_confirmed_at": "2026-12-21T00:00:00Z",
            "app_metadata": {"ainigma_range_operator": "range"},
            "factors": [],
        }

    def session(self):
        return {"access_token": SESSION, "user": self.user}

    def paths(self):
        return [request.args[0] for request in self.auth.post.call_args_list]

    def verified_session(self):
        verified_user = self.user | {
            "factors": [{"id": FACTOR, "factor_type": "totp", "status": "verified"}]
        }
        return {"access_token": MFA_SESSION, "user": verified_user}

    def test_new_operator_registers_the_auth_assigned_uuid_and_display_name(self):
        self.auth.post.side_effect = [
            {"id": USER},
            self.session(),
            {"id": FACTOR, "totp": {"secret": TOTP_SECRET}},
            {"id": CHALLENGE},
            self.verified_session(),
            {},
        ]

        self.enterContext(patch("builtins.input", side_effect=[DISPLAY_NAME, EMAIL]))
        self.prompt.side_effect = [PASSWORD, PASSWORD, CODE]
        register = Mock()
        operator.setup(self.auth, "range", register)

        register.assert_called_once_with(UUID(USER), DISPLAY_NAME)
        self.assertEqual(
            self.paths(),
            [
                "/admin/users",
                "/token?grant_type=password",
                "/factors",
                f"/factors/{FACTOR}/challenge",
                f"/factors/{FACTOR}/verify",
                "/logout?scope=local",
            ],
        )
        create = self.auth.post.call_args_list[0].args[1]
        self.assertNotIn("id", create)
        self.assertIs(create["email_confirm"], True)
        self.assertEqual(create["app_metadata"], {"ainigma_range_operator": "range"})
        self.assertEqual(self.prompt.call_count, 3)
        self.assertNotIn(TOTP_SECRET, self.stdout.getvalue())

    def test_existing_unmarked_user_cannot_enter_mfa(self):
        self.user["user_metadata"] = self.user.pop("app_metadata")
        self.auth.post.side_effect = [
            operator.AuthError(422, "email_exists"),
            self.session(),
            {},
        ]

        with self.assertRaises(SystemExit):
            operator.provision(self.auth, EMAIL, PASSWORD, "range")

        self.assertEqual(
            self.paths()[:2], ["/admin/users", "/token?grant_type=password"]
        )
        self.assertEqual(self.paths()[2:], ["/logout?scope=local"])
        self.prompt.assert_not_called()

    def test_retry_challenges_existing_verified_totp_without_enrolling_again(self):
        self.user["factors"] = self.verified_session()["user"]["factors"]
        self.auth.post.side_effect = [
            operator.AuthError(422, "email_exists"),
            self.session(),
            {"id": CHALLENGE},
            self.verified_session(),
            {},
        ]

        self.assertEqual(
            operator.provision(self.auth, EMAIL, PASSWORD, "range"), UUID(USER)
        )

        self.assertEqual(
            self.paths(),
            [
                "/admin/users",
                "/token?grant_type=password",
                f"/factors/{FACTOR}/challenge",
                f"/factors/{FACTOR}/verify",
                "/logout?scope=local",
            ],
        )
        verify = self.auth.post.call_args_list[3]
        self.assertEqual(verify.args[1], {"challenge_id": CHALLENGE, "code": CODE})
        self.assertNotIn(TOTP_SECRET, self.stderr.getvalue())
        self.auth.request.assert_not_called()

    def test_interrupted_setup_replaces_only_its_unverified_factor(self):
        incomplete = {
            "id": FACTOR,
            "status": "unverified",
            "factor_type": "totp",
            "friendly_name": operator.FACTOR_NAME,
        }
        self.user["factors"] = [
            incomplete,
            incomplete | {"id": USER, "friendly_name": "Other device"},
        ]
        self.auth.post.side_effect = [
            operator.AuthError(422, "email_exists"),
            self.session(),
            {"id": FACTOR, "totp": {"secret": TOTP_SECRET}},
            {"id": CHALLENGE},
            self.verified_session(),
            {},
        ]
        self.assertEqual(
            operator.provision(self.auth, EMAIL, PASSWORD, "range"), UUID(USER)
        )
        self.auth.request.assert_called_once_with(
            "DELETE", f"/factors/{FACTOR}", {}, SESSION
        )

    def test_failed_mfa_blocks_registration(self):
        self.auth.post.side_effect = [
            {"id": USER},
            self.session(),
            {"id": FACTOR, "totp": {"secret": TOTP_SECRET}},
            {"id": CHALLENGE},
            operator.AuthError(422, "mfa_verification_failed"),
            {},
        ]
        self.enterContext(patch("builtins.input", side_effect=[DISPLAY_NAME, EMAIL]))
        self.prompt.side_effect = [PASSWORD, PASSWORD, CODE]
        register = Mock()

        with self.assertRaises(operator.AuthError):
            operator.setup(self.auth, "range", register)

        self.assertIn(f"/factors/{FACTOR}/verify", self.paths())
        register.assert_not_called()

    def test_invalid_display_name_stops_before_auth(self):
        register = Mock()
        for invalid in ("   ", "a" * 101, "operator\x1b[0m"):
            with self.subTest(display_name=invalid), patch(
                "builtins.input", return_value=invalid
            ):
                with self.assertRaisesRegex(SystemExit, "Display name"):
                    operator.setup(self.auth, "range", register)
        self.auth.post.assert_not_called()
        register.assert_not_called()


class AuthRequestTests(unittest.TestCase):
    def test_enrollment_accepts_inline_qr_image_but_bounds_response_size(self):
        client = self.enterContext(patch.object(operator, "HTTPConnection"))
        response = client.return_value.getresponse.return_value
        response.status = 200
        response.read.return_value = b'{"qr_code":"' + b"x" * 400_000 + b'"}'
        auth = operator.Auth("127.0.0.1:881", "public", "private")
        self.assertEqual(len(auth.post("/factors", {}, SESSION)["qr_code"]), 400_000)
        response.read.return_value = b"x" * (operator.MAX_RESPONSE + 1)
        with self.assertRaises(SystemExit):
            auth.post("/factors", {}, SESSION)

    def test_only_admin_creation_uses_privileged_key_and_errors_hide_response(self):
        secret_key = "sb_secret_test"
        public_key = "sb_publishable_test"
        gateway = "127.0.0.1:881"
        client = self.enterContext(patch.object(operator, "HTTPConnection"))
        request = client.return_value.request
        client.return_value.getresponse.side_effect = [
            Mock(status=200, **{"read.return_value": b"{}"}),
            Mock(status=401, **{"read.return_value": b'{"msg":"sb_secret_test"}'}),
        ]
        auth = operator.Auth(gateway, public_key, secret_key)

        auth.post("/admin/users", {})
        with self.assertRaises(operator.AuthError) as failure:
            auth.post(f"/factors/{FACTOR}/verify", {}, SESSION)

        self.assertEqual(client.call_args_list, [call(gateway, timeout=10)] * 2)
        self.assertEqual(
            [entry.args[:2] for entry in request.call_args_list],
            [
                ("POST", "/auth/v1/admin/users"),
                ("POST", f"/auth/v1/factors/{FACTOR}/verify"),
            ],
        )
        admin_headers, user_headers = [
            entry.args[3] for entry in request.call_args_list
        ]
        self.assertEqual(admin_headers["apikey"], secret_key)
        self.assertEqual(user_headers["apikey"], public_key)
        self.assertEqual(user_headers["Authorization"], f"Bearer {SESSION}")
        self.assertNotIn(secret_key, str(failure.exception))


if __name__ == "__main__":
    unittest.main()
