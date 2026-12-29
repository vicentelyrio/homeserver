#!/usr/bin/env bash
# Regressions a syntax check cannot see. Nothing contacts a server or changes
# this machine: roles run with --check on a copy where the apt module is a fake,
# and systemctl and the Proxmox commands are stubs. The systemd module is the
# real one: it fails on units that do not exist, also with --check.
#   tests/role-guards.sh [repo dir]
set -euo pipefail
repo="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

mkdir -p "$out/library" "$out/bin" "$out/units"
cp -R "$repo"/{roles,playbooks,filter_plugins,apps,inventories,tests} "$out/"
rm -rf "$out/inventories/home" # private; only the example is used
cat >"$out/library/fake_apt.py" <<'PY'
#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
import os
m = AnsibleModule({"name": {"type": "raw"}, "state": {}}, supports_check_mode=True)
m.exit_json(changed=os.path.exists(os.environ["FAKE_DIR"] + "/fresh"))
PY
find "$out/roles" -name '*.yml' -exec perl -pi -e \
  "s/ansible\\.builtin\\.apt:/fake_apt:/; s#/etc/systemd/system#$out/units#; s#/usr/sbin/sshd#$out/bin/sshd#; s#/proc/mdstat#$out/mdstat#" {} +

stub() { printf '#!/bin/sh\n%s\n' "$2" >"$out/bin/$1"; chmod +x "$out/bin/$1"; }
stub pvesh 'echo "[]"'
stub pveam 'echo'
stub pct 'echo "VMID Status Lock Name"; echo "100 running  up"; echo "101 stopped  down"'
stub rustic 'echo "rustic 0.12.0"'
echo 'Personalities : ' >"$out/mdstat"
# ssh runs; any other unit exists only as a file in $out/units, disabled and
# stopped. Like the real one, `show` exits 0 for a missing unit.
cat >"$out/bin/systemctl" <<'SH'
#!/bin/sh
known() { [ "$1" = ssh ] || [ -e "$FAKE_DIR/units/$1" ]; }
case "$1" in
  show)
    if ! known "$2"; then printf 'LoadState=not-found\nActiveState=inactive\n'
    elif [ "$2" = ssh ]; then printf 'LoadState=loaded\nActiveState=active\n'
    else printf 'LoadState=loaded\nActiveState=inactive\n'; fi ;;
  is-enabled) known "$2" && echo disabled; exit 1 ;;
  *) echo "$*" >>"$FAKE_DIR/systemctl.log" ;;
esac
SH
chmod +x "$out/bin/systemctl"
stub findmnt 'exit 1'
stub mountpoint 'exit 1'

export FAKE_DIR="$out" PATH="$out/bin:$PATH" ANSIBLE_LIBRARY="$out/library"
export ANSIBLE_ROLES_PATH="$out/roles" ANSIBLE_FILTER_PLUGINS="$out/filter_plugins"
export ANSIBLE_COLLECTIONS_PATH="$repo/.ansible/collections:$PWD/.ansible/collections:$HOME/.ansible/collections"
printf "[defaults]\n" >"$out/ansible.cfg"
export ANSIBLE_CONFIG="$out/ansible.cfg" ANSIBLE_NOCOLOR=1 ANSIBLE_LOCALHOST_WARNING=false
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; [[ -z ${2:-} ]] || grep -E 'fatal:|ERROR|msg:' "$2" | head -8 || true; }

# The four groups are independent and run at the same time, each with its own log.
# --- sshd: a config change reloads sshd, but only when `sshd -t` accepts it ---
test_sshd() {
local log="$out/sshd.log"
cat >"$out/sshd.yml" <<'PLAY'
- hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - ansible.builtin.command: "true"
      notify: Validate and reload sshd
  handlers:
    - ansible.builtin.import_tasks: roles/pve_base/handlers/main.yml
PLAY
stub sshd 'exit 0'; : >"$out/systemctl.log"
ansible-playbook -i localhost, "$out/sshd.yml" >"$log" 2>&1 || bad "sshd play failed" "$log"
if grep -q '^reload ssh$' "$out/systemctl.log"; then ok "sshd is reloaded after a config change"
else bad "sshd is not reloaded after a config change"; fi
stub sshd 'exit 1'; : >"$out/systemctl.log"
if ansible-playbook -i localhost, "$out/sshd.yml" >"$log" 2>&1 || [[ -s $out/systemctl.log ]]; then
  bad "an invalid sshd config was accepted or loaded"
elif ! grep -q 'HANDLER.*Validate' "$log"; then bad "the sshd check did not run" "$log"
else ok "an invalid sshd config stops the play before the reload"; fi

}

# --- fresh host: the whole preview after host.yml, with -v ---
test_preview() {
local log="$out/preview.log"
cat >"$out/preview.yml" <<'PLAY'
- ansible.builtin.import_playbook: playbooks/storage.yml
- ansible.builtin.import_playbook: playbooks/backup.yml
- hosts: proxmox
  gather_facts: false
  roles: [lxc]
PLAY
cat >"$out/vars.json" <<JSON
{"ansible_connection": "local", "ansible_python_interpreter": "$(command -v python3)",
 "data_root": "$out/data", "media_root": "$out/media",
 "pve_storage_dirs": [{"id": "b", "path": "$out/data/vzdump", "content": "backup"}],
 "pve_backup_rustic_bin": "$out/bin/rustic", "pve_backup_config_dir": "$out/etc-rustic",
 "pve_backup_hooks_dir": "$out/hooks", "rustic_password": "CANARY-rustic",
 "rustic_s3_access_key_id": "CANARY-id", "rustic_s3_secret_access_key": "CANARY-s3"}
JSON
# Containers without devices: the test machine has none of them.
cat >"$out/devices.py" <<'PY'
import re, sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(re.sub(r"    devices:\n(      - .*\n)+", "    devices: []\n", t))
PY
python3 "$out/devices.py" "$out/inventories/example/group_vars/all/main.yml"
preview() { ansible-playbook -v --check -i "$out/inventories/example" -e "@$out/vars.json" "$@" >"$log" 2>&1; }

touch "$out/fresh"
if preview "$out/preview.yml"; then ok "--check works on a fresh host"
else bad "--check fails on a fresh host" "$log"; fi
if preview "$out/playbooks/backup.yml" && ! grep -q CANARY "$log"; then ok "-v shows no backup secrets"
else bad "-v shows backup secrets, or backup.yml failed"; fi

# Installed but disabled timers must still show up as a change (drift check).
touch "$out/units/homelab-backup.timer" "$out/units/homelab-backup-check.timer"
if preview "$out/playbooks/backup.yml" && [[ $(grep -cE '^changed: .*item=homelab-backup(-check)?\.timer\)' <(sed -n '/^TASK.*Enable the backup timers/,/^TASK/p' "$log")) -eq 2 ]]; then
  ok "--check still reports disabled backup timers"
else bad "--check hid disabled backup timers, or backup.yml failed" "$log"; fi

# With mdadm installed, a missing disk must still be an error (drift check).
rm "$out/fresh"; stub mdadm 'exit 0'
if preview "$out/playbooks/storage.yml"; then bad "--check hid a missing data disk"
elif grep -q 'Missing filesystems' "$log"; then ok "--check still reports a missing data disk"
else bad "storage.yml failed for another reason" "$log"; fi

}

# --- app secrets with -v ---
test_apps() {
local log="$out/apps.log"
if RENDER_DIR="$out/render" ansible-playbook -v -i "$out/inventories/example" "$out/tests/render-apps.yml" >"$log" 2>&1; then
  if grep -qE "ExamplePassword1234|example-(tunnel|cloudflare|rcon)|a-fake-hash|tskey-auth-example" "$log"; then
    bad "-v shows app secrets"
  else ok "-v shows no app secrets"; fi
else bad "apps did not render" "$log"; fi

}

# --- running containers join the inventory, with the host's SSH port and key ---
test_port() {
local log="$out/port.log" h
cat >"$out/port.yml" <<'PLAY'
- ansible.builtin.import_playbook: playbooks/lxc_inventory.yml
- hosts: localhost
  gather_facts: false
  tasks:
    - ansible.builtin.assert:
        that:
          - groups.lxc_guests == ['up'] # `down` is stopped
          - (hostvars.up.ansible_port | default(0) | int) == want_port
          - hostvars.up.ansible_ssh_private_key_file | default('') == want_key
PLAY
port_run() { # <extra host vars> <expected port, 0 = unset> <expected key>
  h="{\"ansible_connection\":\"local\",\"lxc_defaults\":{},\"containers\":[{\"vmid\":100,\"hostname\":\"up\"},{\"vmid\":101,\"hostname\":\"down\"}]$1}"
  echo "{\"all\":{\"children\":{\"proxmox\":{\"hosts\":{\"pve\":$h}}}}}" >"$out/inv.json"
  ansible-playbook -i "$out/inv.json" -e "{\"want_port\":$2,\"want_key\":\"$3\"}" "$out/port.yml" >"$log" 2>&1
}
if port_run ',"ansible_port":2222,"ansible_ssh_private_key_file":"/k"' 2222 /k; then ok "running containers use the host's SSH port and key"
else bad "running containers are missing, or lose the host's SSH port or key" "$log"; fi
if port_run '' 0 ''; then ok "running containers are found with the default port and key"
else bad "running containers are missing with the default port and key" "$log"; fi
}

groups=(sshd preview apps port)
for g in "${groups[@]}"; do "test_$g" >"$out/$g.result" 2>&1 & done
wait
results="$(for g in "${groups[@]}"; do cat "$out/$g.result"; done)"
echo "$results"
# Every check must have reported: a group that died early is a failure too.
[[ $(grep -c '^ok: ' <<<"$results") -eq 9 ]] && ! grep -q '^FAIL: ' <<<"$results"
