"""Unit tests for filter_plugins/dotenv.py. CI also feeds the rendered .env
files to `docker compose config` (tests/compose-config.sh) to prove Compose
reads them back unchanged."""

import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "filter_plugins"))

from ansible.errors import AnsibleFilterError  # noqa: E402

import dotenv as D  # noqa: E402

ARGON = "$argon2id$v=19$m=19456,t=2,p=1$c2FsdHNhbHQ$1qXQ6nY0dJb0f+0m8nq8Zw"


class Quote(unittest.TestCase):
    def test_argon2_hash_is_literal(self):
        self.assertEqual(D.dotenv_quote(ARGON), "'" + ARGON + "'")

    def test_embedded_quote(self):
        self.assertEqual(D.dotenv_quote("it's"), "'it\\'s'")

    def test_scalars(self):
        self.assertEqual(D.dotenv_quote(True), "'true'")
        self.assertEqual(D.dotenv_quote(25565), "'25565'")
        self.assertEqual(D.dotenv_quote(None), "''")
        self.assertEqual(D.dotenv_quote("a b # c"), "'a b # c'")

    def test_refused(self):
        for bad in ("line1\nline2", "ends with \\", "x\\'y"):
            with self.assertRaises(AnsibleFilterError):
                D.dotenv_quote(bad)


class File(unittest.TestCase):
    def test_render(self):
        self.assertEqual(D.dotenv({"A": "1", "HASH": ARGON}),
                         "A='1'\nHASH='" + ARGON + "'\n")
        self.assertEqual(D.dotenv({}), "")

    def test_bad_key(self):
        with self.assertRaises(AnsibleFilterError):
            D.dotenv({"BAD-KEY": "x"})


if __name__ == "__main__":
    unittest.main()
