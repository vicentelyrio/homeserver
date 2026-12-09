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
  source (or one without a password) is refused

Run all of it locally with `make check`.

## Integration: a disposable Proxmox VM

Roles that touch disks are tested on a throwaway Proxmox VE VM, never on the
real host. The test VM is the **only** place where arrays are created, by hand.

1. On any hypervisor (the real PVE host, or libvirt on a laptop), create a VM
   with 4 GB RAM, nested virtualization on, one 32 GB OS disk and **two extra
   8 GB disks**. Install PVE 9 into it with the automated installer
   (docs/bootstrap.md), using the OS disk's serial in the filter.
2. Inside the test VM, build a fake data array by hand:

   ```sh
   mdadm --create /dev/md0 --level=1 --raid-devices=2 /dev/sdb /dev/sdc
   mkfs.ext4 /dev/md0
   blkid /dev/md0          # put this UUID in the test inventory's storage_mounts
   ```

3. Point a test inventory at the VM and check:

   | Step | Expect |
   |---|---|
   | `discover.yml` | lists md0 and suggests a `storage_mounts` entry |
   | `storage.yml` | mounts md0; mdadm.conf written; no `--assemble` run (array active) |
   | `storage.yml` again | `changed=0` |
   | `umount /srv/data; mdadm --stop /dev/md0`, then `storage.yml` | assembles md0 (never creates), mounts it |
   | wrong UUID in `storage_mounts` | fails **before** touching fstab |
   | `backup.yml`, `rustic -P local init`, `systemctl start homelab-backup` | snapshot created; `rustic -P local snapshots` lists it |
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
