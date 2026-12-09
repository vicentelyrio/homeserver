#!/bin/sh
# Runs `docker compose config` on every app rendered by tests/render-apps.yml,
# and proves Compose reads a single-quoted .env value (Argon2 hash with `$` and
# an embedded quote) back unchanged. Skipped where Docker is not installed.
#   tests/compose-config.sh <render dir>
set -eu
dir=$1
if ! docker compose version >/dev/null 2>&1; then
  echo "skip: docker compose not available"
  exit 0
fi
for d in "$dir"/*/; do
  [ -f "$d/compose.yaml" ] || continue
  docker compose --project-directory "$d" config --quiet
  echo "ok: compose config $(basename "$d")"
done
# `config` prints a Compose file, where a literal `$` is written `$$`. Had the
# value been interpolated, each `$name` would have become empty instead.
want='$argon2id$v=19$m=19456,t=2,p=1$ZXhhbXBsZQ$it'"'"'s-a-fake-hash'
got=$(docker compose --project-directory "$dir/attic" config --format json |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["attic"]["environment"]["VAULT_OWNER_PASSWORD_HASH"].replace("$$", "$"))')
if [ "$got" != "$want" ]; then
  echo "FAIL: .env value read back as: $got"
  exit 1
fi
echo "ok: single-quoted .env value read back literally"
