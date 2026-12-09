"""Render Docker Compose .env files safely (tests/test_dotenv.py).

Every value is single-quoted: Compose uses single-quoted values literally (no
`$` interpolation), so Argon2 hashes and passwords need no `$$` escaping. An
embedded `'` is escaped as `\\'`, the only escape Compose honours there.
Values that Compose could misread are refused instead of mangled.
"""

import re

from ansible.errors import AnsibleFilterError

KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def dotenv_quote(value):
    if isinstance(value, bool):
        value = "true" if value else "false"
    s = "" if value is None else str(value)
    if "\n" in s or "\r" in s:
        raise AnsibleFilterError("dotenv: multi-line values are not supported")
    if s.endswith("\\") or "\\'" in s:
        raise AnsibleFilterError(
            "dotenv: a backslash before a quote or at the end is ambiguous in a "
            "single-quoted .env value")
    return "'" + s.replace("'", "\\'") + "'"


def dotenv(mapping):
    lines = []
    for key, value in (mapping or {}).items():
        if not KEY_RE.match(str(key)):
            raise AnsibleFilterError("dotenv: invalid variable name %r" % (key,))
        lines.append("%s=%s" % (key, dotenv_quote(value)))
    return "\n".join(lines) + ("\n" if lines else "")


class FilterModule(object):
    def filters(self):
        return {"dotenv": dotenv, "dotenv_quote": dotenv_quote}
