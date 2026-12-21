"""Check the database host's credential export at the application boundary."""

import runpy
import sys
import unittest
from uuid import uuid4

remote_credentials = runpy.run_path(sys.argv.pop(1))["remote_credentials"]


class CredentialExportTests(unittest.TestCase):
    def setUp(self):
        self.key = "sb_publishable_test"
        self.salt = "f" * 64
        self.pepper = str(uuid4())
        self.passwords = {
            "api": "a" * 64,
            "builder": "b" * 64,
            "ingress": "c" * 64,
            "sandbox": "d" * 64,
        }

        def url(login, service):
            return f"postgresql://{login}:{self.passwords[service]}@127.0.0.1:5432/postgres?sslmode=disable"

        self.api = "RANGE_DATABASE_URL=" + url("ainigma_range_api_login", "api")
        self.other = [
            "DATABASE_URL=" + url("ainigma_range_builder", "builder"),
            "AINIGMA_INGRESS_DATABASE_URL=" + url("ainigma_range_ingress", "ingress"),
            "AINIGMA_SANDBOX_WORKER_DATABASE_URL="
            + url("ainigma_range_sandbox", "sandbox"),
            f"RANGE_PUBLISHABLE_KEY={self.key}",
            f"FLAG_SALT={self.salt}",
            f"PEPPER_KEY_ID={self.pepper}",
        ]

    def test_import_preserves_each_service_identity_regardless_of_order(self):
        self.assertEqual(
            remote_credentials([*self.other, self.api]),
            (self.key, self.salt, self.pepper, self.passwords),
        )

    def test_incomplete_duplicate_or_privileged_exports_are_rejected(self):
        for fields in (
            [],
            [self.api, self.api],
            [self.other[0]],
            ["POSTGRES_PASSWORD=admin"],
        ):
            with self.subTest(fields=fields), self.assertRaises(SystemExit):
                remote_credentials([*fields, *self.other])

    def test_cannot_redirect_a_connection_or_reuse_an_identity(self):
        for source, replacement in (
            ("127.0.0.1", "otherhost"),
            ("sslmode=disable", "sslmode=require"),
            ("ainigma_range_api_login", "postgres"),
            (self.passwords["api"], self.passwords["builder"]),
            (self.passwords["api"], self.salt),
        ):
            with self.subTest(replacement=replacement), self.assertRaises(SystemExit):
                remote_credentials([self.api.replace(source, replacement), *self.other])


if __name__ == "__main__":
    unittest.main()
