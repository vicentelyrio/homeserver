# Testing

## CI (every push)

- yamllint, ansible-lint (production profile), `--syntax-check` of every playbook
- gitleaks on the full history, plus a canary proving it blocks a planted secret
- `tests/installer-guard.sh`: the answer file renders as valid TOML and loose
  disk filters are refused
- `tests/test_lxc_config.py` (unit) + `tests/render-lxc.yml`: the pct config
  diff is a no-op on a container `pct create` just made, keeps the MAC and
  GUI-only settings, removes unlisted bind mounts, never shrinks disks, and
  refuses protected mount sources
- `tests/test_dotenv.py` + `tests/render-apps.yml` + `tests/compose-config.sh`:
  every catalog app renders from the example inventory; images are pinned by
  tag + digest; no secret reaches `compose.yaml`; hooks pass `bash -n`;
  `docker compose config` accepts each project and reads an Argon2 hash with
  `$` and `'` from `.env` back unchanged
- `tests/backup-guard.sh` + `tests/render-backup.yml`: rustic profiles render as
  valid TOML, scripts pass `bash -n`, and a local repository inside a backup
  source (or one without a password) is refused; a missing source is reported and
  the rest backed up; both units send an alert that holds no raw rustic output
- `tests/sqlite-hooks.py`: the Plex, Home Assistant and attic hooks save a
  consistent copy of a database that is being written to
- `tests/role-guards.sh`: an sshd change is validated, then reloaded; `--check`
  works on a fresh host but still reports a missing data disk; `-v` prints no
  secrets; running containers join the inventory with the host's SSH port and key

Run all of it locally with `make check`.

## Integration: a disposable Proxmox VM

Roles that touch disks are tested on a throwaway Proxmox VE VM, never on the
real host. The test VM is the **only** place where arrays are created, by hand.

1. Create the VM. On a Linux machine with KVM, `scripts/test-vm.sh` does it
   with plain QEMU, as files under `~/.local/share/homeserver/test-vm` (no
   root, no host disk touched). It makes a 64 GB OS disk (serial
   `PVETEST-OS`) and two 16 GB data disks, and forwards SSH to
   `127.0.0.1:2222` and the web UI to `https://127.0.0.1:8006`.

   ```sh
   scripts/test-vm.sh create
   ansible-playbook -i inventories/test playbooks/installer.yml
   installer/build-iso.sh ~/Downloads/proxmox-ve_9.x.iso installer/out/pve/answer.toml
   scripts/test-vm.sh install ~/Downloads/proxmox-ve_9.x-auto.iso   # window closes when done
   scripts/test-vm.sh start
   scripts/test-vm.sh ssh true            # first login, checks the key works
   scripts/test-vm.sh stop && scripts/test-vm.sh snapshot fresh && scripts/test-vm.sh start
   ```

   `scripts/test-vm.sh revert fresh` (with the VM stopped) returns to the
   clean install at any point. Anywhere else (the real PVE host, libvirt),
   create the same VM by hand: 4+ GB RAM, one OS disk, two extra disks.

   A test inventory lives in `inventories/test/` (git-ignored, like every
   inventory but the example). Start from a copy of `inventories/example/`
   and change:

   ```yaml
   # hosts.yml
   pve:
     ansible_host: 127.0.0.1
     ansible_port: 2222
   # host_vars/pve.yml
   installer_disk_filter: {ID_SERIAL_SHORT: PVETEST-OS}
   installer_network_source: from-dhcp     # the VM gets 10.0.2.15
   # containers: static IPs in 10.0.2.100-250, gateway 10.0.2.2, DNS 10.0.2.3
   ```

   Use throwaway secrets. Every reinstall gets a new host key: run
   `ssh-keygen -R '[127.0.0.1]:2222'`, then `scripts/test-vm.sh ssh true`.
2. Inside the test VM, build a fake data array by hand:

   ```sh
   # scripts/test-vm.sh ssh, then:
   mdadm --create /dev/md0 --level=1 --raid-devices=2 /dev/sdb /dev/sdc
   mkfs.ext4 /dev/md0
   blkid /dev/md0          # put this UUID in the test inventory's storage_mounts
   ```

3. Point a test inventory at the VM and check:

   | Step | Expect |
   |---|---|
   | `site.yml --check` on the fresh install | finishes; says arrays and mounts are left out |
   | `host.yml`, then `ssh -o PubkeyAuthentication=no` | password login refused without a reboot; the key still works |
   | `discover.yml` | lists md0 and suggests a `storage_mounts` entry |
   | `storage.yml` | mounts md0; mdadm.conf written; no `--assemble` run (array active) |
   | `storage.yml` again | `changed=0` |
   | `umount /srv/data; mdadm --stop /dev/md0`, then `storage.yml` | assembles md0 (never creates), mounts it |
   | wrong UUID in `storage_mounts` | fails **before** touching fstab |
   | `backup.yml`, `rustic -P local init`, `systemctl start homelab-backup` | snapshot created; `rustic -P local snapshots` lists it |
   | a missing folder in `rustic_sources`, then a backup | snapshot of the rest; alert received |
   | `systemctl start homelab-backup-alert@test.service` | alert received |
   | after `apps.yml` and a backup | Plex, Home Assistant and attic databases in the dumps folder |
   | `restore.yml` into an empty dir | files restored with numeric owners intact |
   | `restore.yml` into a non-empty dir | refused |
   | `containers.yml` with two containers | both created, started, Docker running (`docker info`: overlayfs) |
   | `containers.yml` again | `changed=0` |
   | change a mount's `ro`, rerun | one `pct set`, container rebooted, mount read-only |
   | wrong vmid (existing container, other hostname) | refused |
   | `lxc_inventory.yml` + `ansible lxc_guests -m ping` | pong through `pct`, no SSH in guests |
   | `apps.yml` (with real or test secrets) | every app up; second run `changed=0` |
   | `systemctl start homelab-backup` | Immich dump in `backups/dumps/immich`; Minecraft save-off/on in the journal |
   | attic drive pointing into `appdata/` | refused |
   | file owned by host uid 1000 in a drive (container `idmap: [1000]`) | writable from attic |

4. Throw the VM away when done.
