# Writes a consistent copy of a live SQLite database to stdout, gzipped.
# Runs inside the container (see templates/backup-hook.j2): python3 -c <this> <db>
# It copies pages through SQLite's backup API, so it works while the app writes,
# in WAL mode, and for databases with app-specific collations (Plex).
import gzip
import os
import shutil
import sqlite3
import sys
import tempfile

db = sys.argv[1]
if not os.path.isfile(db):
    sys.exit("no such database: " + db)
size = os.path.getsize(db) + (os.path.getsize(db + "-wal") if os.path.exists(db + "-wal") else 0)
with tempfile.TemporaryDirectory(dir="/var/tmp") as tmp:
    if shutil.disk_usage(tmp).free < size * 1.2:
        sys.exit("not enough free space in /var/tmp to copy " + db)
    copy = os.path.join(tmp, "copy.db")
    src = sqlite3.connect(db, timeout=60)
    dst = sqlite3.connect(copy)
    src.backup(dst)
    dst.close()
    src.close()
    # gzip carries a checksum: the host notices a truncated or altered stream.
    with open(copy, "rb") as f, gzip.open(sys.stdout.buffer, "wb", compresslevel=1) as out:
        shutil.copyfileobj(f, out, 1 << 20)
