#!/usr/bin/env bash
# With this repo's ansible.cfg, tasks must see decrypted values from
# group_vars/all/*.sops.yml, not the ENC[...] text. Uses a throwaway age key.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

for tool in sops age-keygen; do
  command -v "$tool" >/dev/null || { echo "SKIPPED: $tool is not installed"; exit 0; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/inv/group_vars/all"
age-keygen -o "$tmp/key" 2>/dev/null
export SOPS_AGE_KEY_FILE="$tmp/key"
echo 'probe: plain-value' >"$tmp/plain.yml"
sops --config /dev/null -e --age "$(age-keygen -y "$tmp/key")" "$tmp/plain.yml" >"$tmp/inv/group_vars/all/secrets.sops.yml"
echo 'localhost ansible_connection=local' >"$tmp/inv/hosts"
cat >"$tmp/play.yml" <<'PLAY'
- hosts: localhost
  gather_facts: false
  tasks:
    - ansible.builtin.assert:
        that: probe == 'plain-value'
PLAY

if ansible-playbook -i "$tmp/inv" "$tmp/play.yml" >"$tmp/log" 2>&1; then
  echo "ok: playbooks see decrypted secrets"
else
  echo "FAIL: playbooks do not see decrypted secrets"; tail -15 "$tmp/log"; exit 1
fi
