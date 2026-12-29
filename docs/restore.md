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

A hot/cold repository in S3 Glacier lists snapshots right away, but its data
must first be restored to readable storage in AWS (hours, and it costs money).
Prefer the local repository or the intact arrays.

Then inspect and move it into place. Use `restore_repo=offsite` if the local
repo is gone too. rustic restores numeric owners, so the shifted UIDs of
unprivileged containers (100000 + uid) survive.

## 4. Containers and apps

```sh
ansible-playbook -i <inv> playbooks/containers.yml
ansible-playbook -i <inv> playbooks/apps.yml
```

Databases whose live files were excluded from backups are restored from the
dumps in `<data_root>/backups/dumps/<app>`:

**Immich** (only if `appdata/immich/postgres` is lost or damaged): restore
the dump, then load it into an empty database before starting the server.

```sh
# on the host: get the dump out of a snapshot
ansible-playbook -i <inv> playbooks/restore.yml -e restore_repo=local \
  -e restore_path=/srv/data/backups/dumps/immich -e restore_target=/root/immich-dump
# in the photos container
pct enter <vmid>
cd /opt/immich && docker compose down
mv data/postgres data/postgres.broken && mkdir data/postgres
docker compose create && docker compose start database   # empty DB
sleep 10
gunzip -c /path/to/immich.sql.gz \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
  | docker exec -i immich_postgres psql --dbname=postgres --username=postgres
docker compose up -d
```

Copy the dump into the container first (`pct push <vmid> <file> <dest>`).
This follows Immich's documented restore; check its backup docs for your
version before running it.

**Plex, Home Assistant, attic**: restore `appdata/<app>`, then replace each
database with its copy from the dumps. The one in `appdata` was copied while the
app was writing and may be corrupt.

| App | Database, in the container |
|---|---|
| Plex | `/opt/plex/data/Library/Application Support/Plex Media Server/Plug-in Support/Databases/com.plexapp.plugins.library.db` and `...library.blobs.db` |
| Home Assistant | `/opt/homeassistant/data/home-assistant_v2.db` |
| attic | `/opt/attic/data/attic.db` |

```sh
# in the container, with the copy pushed to /root/attic.db (pct push)
cd /opt/attic && docker compose stop
db=/opt/attic/data/attic.db
rm -f "$db-wal" "$db-shm"       # they belong to the old file and would damage the copy
cat /root/attic.db > "$db"      # keeps the owner and mode
docker compose start
```

**Minecraft, Traefik**: their state is plain files in `appdata/<app>`; restoring
the folder is enough.

## Proxmox config

`/etc/pve` is rebuilt by the playbooks; nothing needs restoring for a single
node. The nightly copy of `config.db` (in `/var/backups/homelab/pve` inside
each snapshot) is there for reference: to look up an old container setting,
restore it to a temp dir and open it with `sqlite3`. Do not copy it over a
running node's database.
