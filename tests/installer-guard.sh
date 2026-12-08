#!/usr/bin/env bash
# The installer playbook must render a valid answer.toml for the example
# inventory and refuse disk filters that could match more than one disk.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

hash='{"installer_root_password_hash":"$6$examplesalt$examplehash"}'
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
pb() { ansible-playbook playbooks/installer.yml -e "$hash" -e "installer_out_dir=$out" "$@" >/dev/null 2>&1; }

fail=0
if pb && python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1],"rb"))' "$out/answer.toml"; then
  echo "ok: example renders valid TOML"
else
  echo "FAIL: example did not render valid TOML"; fail=1
fi
for bad in '{"ID_SERIAL":"Samsung*"}' '{"ID_MODEL":"Samsung SSD 870"}' '{"ID_WWN":""}' '{}'; do
  if pb -e "{\"installer_disk_filter\":$bad}"; then
    echo "FAIL: accepted loose disk filter $bad"; fail=1
  else
    echo "ok: refused disk filter $bad"
  fi
done
exit "$fail"
