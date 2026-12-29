# Operations

Day-to-day work once the server is running. `<inv>` is your private
inventory, e.g. `../homeserver-private/inventory`.

## Drift check

Edits made outside Ansible (web UI, `pct set`, hand-edited files) are drift:
the next `site.yml` run would undo them. `scripts/drift-check.sh` runs
`site.yml --check --diff`, which changes nothing, and reports what would
change.

```sh
make drift INV=<inv>          # or: scripts/drift-check.sh <inv>
```

| Exit | Meaning |
|---|---|
| 0 | no drift |
| 1 | drift: the report lists each task that would change |
| 2 | the run failed or a host was unreachable |

The full log is kept at `~/.local/state/homeserver/drift.log` (mode 0600).
Tasks that handle secrets set `no_log`, so the log holds no secret values.

When it reports drift, decide which side is right: put the change into the
inventory (and commit it), or run the playbook to undo it.

### Run it nightly on the controller

The controller needs this repo, the private inventory, the venv
(`make setup`) and your age key, readable without a prompt by the user that
runs the job. Example with a systemd user timer (Linux):

```ini
# ~/.config/systemd/user/homeserver-drift.service
[Unit]
Description=homeserver drift check

[Service]
Type=oneshot
WorkingDirectory=%h/Projects/homeserver
Environment=DRIFT_NOTIFY=mail -s "homeserver drift" you@example.com
ExecStart=%h/Projects/homeserver/scripts/drift-check.sh %h/Projects/homeserver-private/inventory
```

```ini
# ~/.config/systemd/user/homeserver-drift.timer
[Unit]
Description=Nightly homeserver drift check

[Timer]
OnCalendar=*-*-* 06:30:00
Persistent=true

[Install]
WantedBy=timers.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now homeserver-drift.timer
loginctl enable-linger "$USER"   # run even when you are not logged in
```

`DRIFT_NOTIFY` is any command that reads the report on stdin: `mail`, a
`curl` to your notification service, or a script of your own. On macOS, use
a launchd agent or cron with the same command line.

Schedule it outside the backup window (03:00 by default) so the two never
compete for the host.

## Updates

| What | How |
|---|---|
| Debian security updates (host and containers) | automatic (unattended-upgrades) |
| Proxmox VE | `ssh root@<host> 'apt update && apt full-upgrade'`, then reboot if a new kernel arrived. Never `apt upgrade` on PVE |
| Docker Engine (in containers) | `pct exec <vmid> -- sh -c 'apt update && apt upgrade'`, or pin `docker_version` and rerun `containers.yml` |
| App images | Renovate opens PRs bumping the tag + digest in `apps/*/app.yml`. Merge, pull, then `ansible-playbook -i <inv> playbooks/apps.yml` |
| rustic | bump `rustic_version` and `rustic_sha256` (from the release's `.sha256` file), run `backup.yml` |
| Ansible collections and tools | Renovate PRs for `requirements*.txt`, `requirements.yml` and pre-commit hooks; then `make setup` |

Read the release notes of Immich before merging its PRs: major releases can
need manual steps. Its database and Redis images are only changed together
with an Immich release (Renovate does not bump them on their own).

## Common changes

- **Add an app**: add `apps/<name>/` (see `apps/README.md`), list it in a
  container's `apps:`, add its data mount, run `containers.yml` then
  `apps.yml`.
- **Change a container** (cores, memory, a mount, a device): edit
  `containers`, run `containers.yml`. Changes that need a restart reboot that
  container (`lxc_reboot_on_pending`).
- **Grow a container's disk**: raise `disk`. Disks never shrink.
- **Expose an app publicly**: add a public hostname to the tunnel in the
  Cloudflare dashboard pointing to the app's LAN URL. Remember the 100 MB
  upload limit through the tunnel.
- **Add a LAN name**: add `{name, url}` to `proxy_routes`, run `apps.yml`
  (Traefik picks the route up without a restart).

## Secrets

Edit with `sops <inv>/group_vars/all/secrets.sops.yml`, then rerun the
playbook that uses the value (`backup.yml` for rustic, `apps.yml` for app
secrets).

Some secrets are only read on first start, and changing them later does
nothing on its own:

- `immich_db_password`: Postgres keeps the old one. Change it inside the
  database first (`ALTER USER postgres PASSWORD '...'`), then in SOPS.
- `attic_owner_password_hash`: seeds the owner account on first boot only;
  change the password in attic.
- `tailscale_authkey`: used until the node is registered; its state is in
  `appdata/minecraft/tailscale`.
- `plex_claim_token`: first start only.

If the age key or a SOPS file may have leaked, rotate the secrets
themselves, not just the encryption.

## Backups

```sh
ssh root@<host> systemctl list-timers 'homelab-backup*'
ssh root@<host> journalctl -u homelab-backup --since yesterday
ssh root@<host> rustic -P local snapshots
```

A repository with `cleanup: false` keeps every snapshot: the nightly job never
runs `forget` or `prune` on it. Use it for archive storage (S3 Glacier), which
bills a minimum time per file and cannot be read directly.

A folder in `rustic_sources` that does not exist is left out: the rest is
backed up, and the run still counts as failed so that you hear about it.

### Alerts

When a backup or check fails, `homelab-backup-alert` sends the script's own
messages. By default it mails root, which Proxmox passes to its notification
system: add a target (SMTP, Gotify, a webhook such as ntfy) and a matcher under
Datacenter > Notifications. To skip Proxmox, set `pve_backup_notify_command` in the
inventory; it gets the report on stdin and the title in `$ALERT_TITLE`:

```yaml
pve_backup_notify_command: >-
  curl -fsS -H "Title: $ALERT_TITLE" --data-binary @- "{{ backup_ntfy_url }}"   # URL from SOPS
```

Always send a test, and check that it reaches your phone:

```sh
ssh root@<host> systemctl start homelab-backup-alert@test.service
```

A server that is off or offline cannot send alerts.

### App databases

Before each backup, hooks save consistent copies of the Immich, Plex, Home
Assistant and attic databases in the dumps folder (`compose_app_dumps_root`). If
a hook fails, the last good copy stays and an alert is sent. This also happens
until an app has created its database on its first start.

A restore is documented in [restore.md](restore.md).
