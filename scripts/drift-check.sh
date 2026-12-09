#!/usr/bin/env bash
# Drift check: would `site.yml` change anything on the server right now?
#
#   scripts/drift-check.sh <inventory> [extra ansible-playbook args]
#   scripts/drift-check.sh --parse <ansible log>      # report only (tests)
#
# Runs site.yml with --check --diff (changes nothing). Exit codes:
#   0  no drift
#   1  drift: some task would change something
#   2  the run failed or a host was unreachable
# On 1 or 2 the report (changed/failed tasks + recap) goes to stdout and, if
# DRIFT_NOTIFY is set, to that command's stdin, e.g.
#   DRIFT_NOTIFY='mail -s "homeserver drift" you@example.com'
# The full log is kept at $DRIFT_LOG (default ~/.local/state/homeserver/drift.log).
# Secrets never reach the log: every task that handles one sets no_log.
set -uo pipefail

report() {
  # Task headers followed by a changed/failed/fatal result, then the recap.
  awk '
    /^TASK \[/ { task = $0; shown = 0; next }
    /^(changed|failed|fatal):/ && !shown { print task; shown = 1 }
    /^(changed|failed|fatal):/ { sub(/ =>.*/, ""); print "  " $0 }
    /^PLAY RECAP/ { recap = 1 }
    recap && NF { print }
  ' "$1"
}

status_of() {
  local log=$1 rc=$2 recap
  recap=$(sed -n '/^PLAY RECAP/,$p' "$log")
  if [ "$rc" -ne 0 ] || [ -z "$recap" ] || grep -Eq '(failed|unreachable)=[1-9]' <<<"$recap"; then
    echo 2
  elif grep -Eq 'changed=[1-9]' <<<"$recap"; then
    echo 1
  else
    echo 0
  fi
}

if [ "${1:-}" = "--parse" ]; then
  log=${2:?usage: $0 --parse <log>}
  status=$(status_of "$log" 0)
  report "$log"
  exit "$status"
fi

inv=${1:?usage: $0 <inventory> [ansible-playbook args]}
shift
cd "$(dirname "$0")/.." || exit 2
playbook=ansible-playbook
[ -x .venv/bin/ansible-playbook ] && playbook=.venv/bin/ansible-playbook

log=${DRIFT_LOG:-$HOME/.local/state/homeserver/drift.log}
mkdir -p "$(dirname "$log")"
umask 077
ANSIBLE_NOCOLOR=1 "$playbook" -i "$inv" playbooks/site.yml --check --diff "$@" >"$log" 2>&1
rc=$?
status=$(status_of "$log" "$rc")

case $status in
  0) echo "no drift ($(date -Is))"; exit 0 ;;
  1) title="drift: site.yml would change the server" ;;
  *) title="drift check FAILED (rc=$rc): see $log" ;;
esac
msg=$(printf '%s\n\n%s\n' "$title" "$(report "$log")")
echo "$msg"
if [ -n "${DRIFT_NOTIFY:-}" ]; then
  printf '%s\n' "$msg" | sh -c "$DRIFT_NOTIFY" || echo "DRIFT_NOTIFY failed" >&2
fi
exit "$status"
