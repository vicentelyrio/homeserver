#!/usr/bin/env bash
# Disposable Proxmox VE test VM on plain QEMU/KVM (Linux), for the integration
# tests in docs/testing.md. Everything lives in files under $VM_DIR: the script
# never opens a host block device.
#
#   scripts/test-vm.sh create              # OS disk + two data disks (sparse qcow2)
#   scripts/test-vm.sh install <auto.iso>  # boot the automated-installer ISO once
#   scripts/test-vm.sh start               # boot from disk, headless, in the background
#   scripts/test-vm.sh ssh [command]       # ssh root@ the VM through the forwarded port
#   scripts/test-vm.sh stop [--force]      # ACPI power-off; --force pulls the plug
#   scripts/test-vm.sh status
#   scripts/test-vm.sh snapshot <name>     # VM must be stopped
#   scripts/test-vm.sh revert <name>       # VM must be stopped
#   scripts/test-vm.sh snapshots
#   scripts/test-vm.sh destroy --yes       # delete $VM_DIR
#
# Settings (environment): VM_DIR, VM_CPUS (4), VM_MEM (8G), VM_OS_SIZE (64G),
# VM_DATA_SIZE (16G), VM_SSH_PORT (2222), VM_WEB_PORT (8006), VM_HTTPS_PORT (8443),
# VM_HTTP_PORT (8080), VM_DISPLAY (gtk for install, none for start).
#
# Network: QEMU user-mode NAT, no root needed. The VM gets 10.0.2.15 by DHCP,
# gateway 10.0.2.2, DNS 10.0.2.3. Give containers static IPs in 10.0.2.100-250.
# Ports are forwarded on 127.0.0.1 only.
set -euo pipefail

VM_DIR="${VM_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/homeserver/test-vm}"
VM_CPUS="${VM_CPUS:-4}"
VM_MEM="${VM_MEM:-8G}"
VM_OS_SIZE="${VM_OS_SIZE:-64G}"
VM_DATA_SIZE="${VM_DATA_SIZE:-16G}"
VM_SSH_PORT="${VM_SSH_PORT:-2222}"
VM_WEB_PORT="${VM_WEB_PORT:-8006}"
VM_HTTPS_PORT="${VM_HTTPS_PORT:-8443}"
VM_HTTP_PORT="${VM_HTTP_PORT:-8080}"

DISKS=(os data1 data2)
PIDFILE="$VM_DIR/qemu.pid"
MONITOR="$VM_DIR/monitor.sock"

die() { echo "test-vm: $*" >&2; exit 1; }
usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

find_firmware() {
  local f
  for f in /usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/OVMF/OVMF_CODE_4M.fd \
           /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2-ovmf/x64/OVMF_CODE.fd \
           /usr/share/qemu/OVMF_CODE.fd; do
    [[ -r $f ]] && { echo "$f"; return; }
  done
  die "no UEFI firmware (OVMF) found; install edk2-ovmf / ovmf"
}

need_tools() {
  local t
  for t in qemu-system-x86_64 qemu-img python3 ssh; do
    command -v "$t" >/dev/null || die "$t not found (Arch: qemu-full or qemu-base + qemu-img; Debian: qemu-system-x86 qemu-utils)"
  done
}

running() { [[ -f $PIDFILE ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }
need_created() { [[ -f $VM_DIR/os.qcow2 ]] || die "no VM in $VM_DIR; run: $0 create"; }
need_stopped() { running && die "the VM is running; run: $0 stop"; return 0; }

monitor() { # send one HMP command to the QEMU monitor
  python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
s.sendall((sys.argv[2] + "\n").encode()); s.close()' "$MONITOR" "$1"
}

qemu_args() {
  local code; code="$(find_firmware)"
  ARGS=(
    -name homeserver-test
    -machine q35,accel=kvm -cpu host -smp "$VM_CPUS" -m "$VM_MEM"
    -drive "if=pflash,format=raw,readonly=on,file=$code"
    -drive "if=pflash,format=raw,file=$VM_DIR/OVMF_VARS.fd"
    -device virtio-scsi-pci,id=scsi0
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$VM_SSH_PORT-:22,hostfwd=tcp:127.0.0.1:$VM_WEB_PORT-:8006,hostfwd=tcp:127.0.0.1:$VM_HTTPS_PORT-:443,hostfwd=tcp:127.0.0.1:$VM_HTTP_PORT-:80"
    -device virtio-net-pci,netdev=net0
    -monitor "unix:$MONITOR,server,nowait"
    -pidfile "$PIDFILE"
  )
  local d i=1
  for d in "${DISKS[@]}"; do
    # Serials show up as ID_SERIAL_SHORT inside the VM (PVETEST-OS, ...).
    ARGS+=(-drive "if=none,id=$d,file=$VM_DIR/$d.qcow2,format=qcow2,discard=unmap,cache=writeback"
           -device "scsi-hd,drive=$d,bus=scsi0.0,serial=PVETEST-${d^^},bootindex=$i")
    i=$((i + 1))
  done
}

cmd_create() {
  [[ -e $VM_DIR/os.qcow2 ]] && die "$VM_DIR already has a VM; destroy it first"
  [[ -r /dev/kvm && -w /dev/kvm ]] || die "/dev/kvm is not usable by $(id -un)"
  mkdir -p "$VM_DIR"; chmod 700 "$VM_DIR"
  local vars; vars="$(dirname "$(find_firmware)")"
  cp "$(ls "$vars"/OVMF_VARS{.4m,_4M,}.fd 2>/dev/null | head -1)" "$VM_DIR/OVMF_VARS.fd" \
    || die "no OVMF_VARS file next to the firmware"
  qemu-img create -q -f qcow2 "$VM_DIR/os.qcow2" "$VM_OS_SIZE"
  qemu-img create -q -f qcow2 "$VM_DIR/data1.qcow2" "$VM_DATA_SIZE"
  qemu-img create -q -f qcow2 "$VM_DIR/data2.qcow2" "$VM_DATA_SIZE"
  echo "Created $VM_DIR: os ($VM_OS_SIZE, serial PVETEST-OS), data1 + data2 ($VM_DATA_SIZE)."
  echo "Installer filter for the test inventory: installer_disk_filter: {ID_SERIAL_SHORT: PVETEST-OS}"
}

cmd_install() {
  local iso="${1:-}"
  [[ -r $iso ]] || die "usage: $0 install <proxmox-ve-auto.iso>"
  need_created; need_stopped
  qemu_args
  ARGS+=(-drive "if=none,id=cd,media=cdrom,readonly=on,file=$(realpath "$iso")"
         -device scsi-cd,drive=cd,bus=scsi0.0,bootindex=0
         -no-reboot  # QEMU exits when the installer reboots: no second install from the ISO
         -display "${VM_DISPLAY:-gtk}")
  echo "Installing from $iso. QEMU exits when the installer finishes; then: $0 start"
  qemu-system-x86_64 "${ARGS[@]}"
  rm -f "$PIDFILE"
}

cmd_start() {
  need_created
  running && { echo "already running (pid $(cat "$PIDFILE"))"; return; }
  qemu_args
  local display="${VM_DISPLAY:-none}"
  if [[ $display == none ]]; then
    qemu-system-x86_64 "${ARGS[@]}" -display none -daemonize
    echo "Started (pid $(cat "$PIDFILE")). ssh: $0 ssh   web UI: https://127.0.0.1:$VM_WEB_PORT"
  else
    qemu-system-x86_64 "${ARGS[@]}" -display "$display"
    rm -f "$PIDFILE"
  fi
}

cmd_stop() {
  running || { echo "not running"; rm -f "$PIDFILE"; return; }
  local pid; pid="$(cat "$PIDFILE")"
  if [[ ${1:-} == --force ]]; then monitor quit; else monitor system_powerdown; fi
  for _ in $(seq 60); do kill -0 "$pid" 2>/dev/null || { rm -f "$PIDFILE"; echo "stopped"; return; }; sleep 1; done
  die "still running after 60 s (no OS answering ACPI?); force it with: $0 stop --force"
}

cmd_status() {
  if running; then echo "running (pid $(cat "$PIDFILE")), ssh on 127.0.0.1:$VM_SSH_PORT"
  elif [[ -f $VM_DIR/os.qcow2 ]]; then echo "stopped ($VM_DIR)"
  else echo "not created"; fi
}

cmd_ssh() {
  running || die "not running"
  # Records the key in ~/.ssh/known_hosts, where Ansible looks too. After a
  # reinstall the key changes: ssh-keygen -R '[127.0.0.1]:<port>'
  exec ssh -p "$VM_SSH_PORT" -o StrictHostKeyChecking=accept-new root@127.0.0.1 "$@"
}

cmd_snapshot() {
  local name="${1:-}" d; [[ -n $name ]] || die "usage: $0 snapshot <name>"
  need_created; need_stopped
  for d in "${DISKS[@]}"; do qemu-img snapshot -c "$name" "$VM_DIR/$d.qcow2"; done
  cp "$VM_DIR/OVMF_VARS.fd" "$VM_DIR/OVMF_VARS.$name.fd"
  echo "snapshot '$name' taken"
}

cmd_revert() {
  local name="${1:-}" d; [[ -n $name ]] || die "usage: $0 revert <name>"
  need_created; need_stopped
  for d in "${DISKS[@]}"; do
    qemu-img snapshot -l "$VM_DIR/$d.qcow2" | awk 'NR>2 {print $2}' | grep -qx "$name" \
      || die "no snapshot '$name' on $d"
  done
  for d in "${DISKS[@]}"; do qemu-img snapshot -a "$name" "$VM_DIR/$d.qcow2"; done
  [[ -f $VM_DIR/OVMF_VARS.$name.fd ]] && cp "$VM_DIR/OVMF_VARS.$name.fd" "$VM_DIR/OVMF_VARS.fd"
  echo "reverted to '$name'"
}

cmd_snapshots() { need_created; qemu-img snapshot -l "$VM_DIR/os.qcow2"; }

cmd_destroy() {
  [[ ${1:-} == --yes ]] || die "this deletes $VM_DIR; run: $0 destroy --yes"
  need_stopped
  [[ -f $VM_DIR/os.qcow2 ]] || { echo "nothing to destroy"; return; }
  rm -rf -- "$VM_DIR"
  echo "deleted $VM_DIR"
}

case "${1:-}" in
  create|install|start|stop|status|ssh|snapshot|revert|snapshots|destroy) need_tools ;;
esac
case "${1:-}" in
  create|install|start|stop|status|ssh|snapshot|revert|snapshots|destroy)
    c="$1"; shift; "cmd_$c" "$@" ;;
  -h|--help|help) usage ;;
  *) usage 1 ;;
esac
