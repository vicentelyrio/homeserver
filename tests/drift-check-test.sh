#!/bin/sh
# scripts/drift-check.sh classifies Ansible logs: no drift / drift / failure.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
drift="$here/../scripts/drift-check.sh"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

cat >"$t/clean.log" <<'LOG'
TASK [pve_base : Install base packages] ****************************************
ok: [pve]

PLAY RECAP *********************************************************************
pve                        : ok=40   changed=0    unreachable=0    failed=0    skipped=3
photos                     : ok=12   changed=0    unreachable=0    failed=0    skipped=1
LOG

cat >"$t/drift.log" <<'LOG'
TASK [pve_base : Harden SSH] ***************************************************
changed: [pve]
--- before: /etc/ssh/sshd_config.d/10-homelab.conf
TASK [compose_app : Start immich] **********************************************
ok: [photos]

PLAY RECAP *********************************************************************
pve                        : ok=40   changed=1    unreachable=0    failed=0    skipped=3
photos                     : ok=12   changed=0    unreachable=0    failed=0    skipped=1
LOG

cat >"$t/failed.log" <<'LOG'
TASK [lxc : Read the live config] **********************************************
fatal: [pve]: FAILED! => {"msg": "boom"}

PLAY RECAP *********************************************************************
pve                        : ok=3    changed=0    unreachable=0    failed=1    skipped=0
LOG

: >"$t/empty.log"

check() {
  set +e
  out=$("$drift" --parse "$t/$1.log")
  rc=$?
  set -e
  if [ "$rc" -ne "$2" ]; then
    echo "FAIL: $1.log exit $rc, want $2"; echo "$out"; exit 1
  fi
  if [ -n "${3:-}" ] && ! printf '%s' "$out" | grep -q "$3"; then
    echo "FAIL: $1.log report lacks '$3'"; echo "$out"; exit 1
  fi
  echo "ok: $1.log -> exit $rc"
}

check clean 0
check drift 1 "Harden SSH"
check failed 2 "Read the live config"
check empty 2   # no recap: the run died early
