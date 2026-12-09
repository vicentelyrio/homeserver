# Restore: dead OS disk → running services

The OS disk holds nothing that can't be rebuilt: everything stateful lives on
the data arrays (`data_root`) or in the rustic repositories. You need:

- this repo and your private inventory (with SOPS secrets)
- your age key (`~/.config/sops/age/keys.txt`), from your password manager
- the data disks, untouched

## 1. Reinstall and reconfigure the host

1. Follow docs/bootstrap.md (render answer file, build ISO, install). The
   installer only wipes the disk matched by `installer_disk_filter`.
2. `ansible-playbook -i <inv> playbooks/host.yml`

## 2. Bring storage back

```sh
ansible-playbook -i <inv> playbooks/discover.yml   # arrays and UUIDs still match?
ansible-playbook -i <inv> playbooks/storage.yml    # assemble + mount, never create
```

If `discover.yml` shows different UUIDs than your inventory (e.g. a disk was
replaced), update `storage_mounts` first. `storage.yml` refuses to touch
fstab while a listed filesystem is missing.

## 3. Backups

```sh
ansible-playbook -i <inv> playbooks/backup.yml
ssh root@<host> rustic -P local snapshots      # and: rustic -P offsite snapshots
```

If the arrays came back intact, `appdata` is already in place: skip to step 4.
If data is missing or damaged, restore it, into an empty path first:

```sh
ansible-playbook -i <inv> playbooks/restore.yml \
  -e restore_repo=local -e restore_path=/srv/data/appdata \
  -e restore_target=/srv/data/restore/appdata
```

Then inspect and move it into place. Use `restore_repo=offsite` if the local
repo is gone too. rustic restores numeric owners, so the shifted UIDs of
unprivileged containers (100000 + uid) survive.

## 4. Containers and apps

```sh
ansible-playbook -i <inv> playbooks/containers.yml
ansible-playbook -i <inv> playbooks/apps.yml
```

Databases whose live files were excluded from backups are restored from the
dumps in `<data_root>/backups/dumps/<app>`. Per-app steps are added with each
app in milestone 5.

## Proxmox config

`/etc/pve` is rebuilt by the playbooks; nothing needs restoring for a single
node. The nightly copy of `config.db` (in `/var/backups/homelab/pve` inside
each snapshot) is there for reference: to look up an old container setting,
restore it to a temp dir and open it with `sqlite3`. Do not copy it over a
running node's database.
