#!/usr/bin/env bash
# The pve_backup role must accept the example settings and refuse a local
# repository that sits inside a backup source.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
secrets='{"rustic_password":"x","rustic_s3_access_key_id":"x","rustic_s3_secret_access_key":"x"}'
pb() {
  cat >"$out/play.yml" <<'PLAY'
- hosts: pve
  gather_facts: false
  tasks:
    - ansible.builtin.include_role:
        name: pve_backup
        tasks_from: validate
PLAY
  ANSIBLE_ROLES_PATH="$PWD/roles" ansible-playbook -i inventories/example "$out/play.yml" -e "$secrets" "$@" >/dev/null 2>&1
}

fail=0
if pb; then echo "ok: example backup settings accepted"; else echo "FAIL: example settings refused"; fail=1; fi
if pb -e '{"rustic_sources":["/srv/data"]}'; then
  echo "FAIL: accepted a local repo inside a source"; fail=1
else
  echo "ok: refused a local repo inside a source"
fi
if pb -e '{"rustic_repos":{"local":{"repository":"/srv/data/backups/rustic"}}}'; then
  echo "FAIL: accepted a repo without a password"; fail=1
else
  echo "ok: refused a repo without a password"
fi
if pb -e '{"rustic_repos":{"offsite":{"repository":"opendal:s3","password":"x","options_cold":{"bucket":"c"}}}}'; then
  echo "FAIL: accepted cold options without repo_hot"; fail=1
else
  echo "ok: refused cold options without repo_hot"
fi
exit "$fail"
