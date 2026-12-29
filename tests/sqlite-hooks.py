"""Runs the rendered pre-backup hooks of the SQLite apps against databases that
are being written to, with a fake `pct`, and checks the saved copies.
  tests/sqlite-hooks.py <render dir of tests/render-apps.yml>"""

import os
import pathlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import threading

root = pathlib.Path(sys.argv[1]).resolve()
APPS = {"plex": 2, "homeassistant": 1, "attic": 1}  # databases per app


def connect(path):
    con = sqlite3.connect(path, timeout=30)
    # Plex indexes use a collation that plain SQLite does not have.
    con.create_collation("icu_root", lambda a, b: (a > b) - (a < b))
    return con


def write(path, stop):
    con = connect(path)
    n = 0
    while not stop.is_set():
        with con:  # one transaction: both tables always have the same rows
            con.execute("INSERT INTO a VALUES (?)", ("x%d" % n * 200,))
            con.execute("INSERT INTO b VALUES (?)", ("x%d" % n * 200,))
        n += 1
        stop.wait(0.001)
    con.close()


with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp)
    (tmp / "bin").mkdir()
    # pct exec <vmid> -- cmd...: run cmd here, with /opt/... below tmp.
    (tmp / "bin/pct").write_text(
        "#!%s\nimport os, sys\na = sys.argv[4:]\n"
        "assert not sys.stdin.isatty()\n"
        "a[-1] = a[-1].replace('/opt/', %r, 1)\nos.execvp(a[0], a)\n" % (sys.executable, str(tmp / "opt") + "/"))
    (tmp / "bin/timeout").write_text('#!/bin/sh\nshift\nexec "$@"\n')
    for f in (tmp / "bin").iterdir():
        f.chmod(0o755)
    env = dict(os.environ, PATH="%s:%s" % (tmp / "bin", os.environ["PATH"]))
    for app, count in APPS.items():
        hook = root / app / "hook-pre.sh"
        dumps = root / "dumps" / app
        dumps.mkdir(parents=True, exist_ok=True)
        # The path is the last quoted or bare /opt/... word before `| gunzip`.
        paths = re.findall(r"(/opt/[^'\n]*?\.db)'? \| gunzip", hook.read_text())
        assert len(paths) == count, "%s: expected %d databases, got %s" % (app, count, paths)
        stop = threading.Event()
        writers = []
        for p in paths:
            live = tmp / p.lstrip("/")
            live.parent.mkdir(parents=True, exist_ok=True)
            con = connect(live)
            con.execute("PRAGMA journal_mode=WAL")
            con.executescript("CREATE TABLE a (v TEXT); CREATE TABLE b (v TEXT);"
                              "CREATE INDEX i ON a (v COLLATE icu_root);")
            con.close()
            writers.append(threading.Thread(target=write, args=(live, stop)))
        try:
            for w in writers:
                w.start()
            stop.wait(0.3)
            subprocess.run(["bash", str(hook)], check=True, env=env, stderr=subprocess.PIPE)
        finally:
            stop.set()
            for w in writers:
                w.join()
        for p in paths:
            con = connect(dumps / pathlib.Path(p).name)
            assert con.execute("PRAGMA integrity_check").fetchall() == [("ok",)], p
            a, b = (con.execute("SELECT count(*) FROM " + t).fetchone()[0] for t in "ab")
            assert a == b > 0, "%s: half a transaction was copied (%d, %d)" % (p, a, b)
            con.close()
        # A missing database fails the hook and keeps the last good copy.
        saved = dumps / pathlib.Path(paths[0]).name
        before = saved.read_bytes()
        (tmp / paths[0].lstrip("/")).unlink()
        assert subprocess.run(["bash", str(hook)], env=env, capture_output=True).returncode != 0, app
        assert saved.read_bytes() == before, app
        print("ok: %s: consistent copy of a live database; a missing one is an error" % app)
