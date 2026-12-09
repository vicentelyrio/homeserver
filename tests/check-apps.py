"""Checks apps rendered by tests/render-apps.yml: YAML/TOML parse, every image
is pinned by digest, no secret value leaks into compose.yaml, .env lines are
single-quoted, hook scripts pass `bash -n`."""

import pathlib
import re
import subprocess
import sys
import tomllib

import yaml

root = pathlib.Path(sys.argv[1])
apps = sorted(p for p in root.iterdir() if (p / "compose.yaml").exists())
assert apps, "nothing rendered under %s" % root
fail = []
for app in apps:
    compose = yaml.safe_load((app / "compose.yaml").read_text())
    for name, svc in compose["services"].items():
        if not re.search(r":[^/@]+@sha256:[0-9a-f]{64}$", svc["image"]):
            fail.append("%s/%s: image not pinned by tag+digest: %s" % (app.name, name, svc["image"]))
    env = (app / ".env").read_text()
    for line in env.splitlines():
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)='(.*)'$", line)
        if not m:
            fail.append("%s: bad .env line: %s" % (app.name, line.split("=")[0]))
            continue
        value = m.group(2)
        if len(value) >= 12 and value in (app / "compose.yaml").read_text():
            fail.append("%s: the value of %s is written into compose.yaml" % (app.name, m.group(1)))
    for f in app.rglob("*"):
        if f.suffix in (".yml", ".yaml") and f.name != "compose.yaml":
            yaml.load(f.read_text(), Loader=yaml.BaseLoader)  # HA's !include is a tag
        elif f.suffix == ".toml":
            tomllib.loads(f.read_text())
        elif f.name.startswith("hook-"):
            subprocess.run(["bash", "-n", str(f)], check=True)
    print("ok: %s" % app.name)
if fail:
    print("\n".join(fail))
    sys.exit(1)
