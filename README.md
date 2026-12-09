# homeserver

Ansible that rebuilds a single-node **Proxmox VE 9** homelab from bare metal:
unattended install, host config, storage mounts, backups, unprivileged LXC
containers and Docker apps inside them.

This repo is **generic**: it holds no real IPs, domains, disk serials or
secrets. You supply those in a private inventory
([docs/private-inventory.md](docs/private-inventory.md)).

## Principles

- **The OS disk is disposable.** App data lives on bind mounts from host
  storage; losing the OS disk costs a reinstall and one playbook run.
- **Disks are never created or wiped.** Existing mdadm arrays are only
  assembled and mounted.
- **No secrets in git.** SOPS + age; gitleaks in pre-commit and CI.
- **Idempotent.** A second run changes nothing; `--check --diff` is safe.

## Quickstart

Controller requirements: Python ≥ 3.13, `sops` and `age` (Linux or macOS).
`make setup` installs a checksum-verified `gitleaks`. Docker is optional: with
it, `make check` also runs `docker compose config` on every app, and
`installer/build-iso.sh` needs it (or Podman).

```sh
make setup          # venv, Python deps, collections, pre-commit hooks
. .venv/bin/activate
make check          # lint, syntax, unit + render tests, gitleaks, canary

# Against your real server, with your private inventory:
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml --check --diff
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml
```

## Layout

| Path | What |
|---|---|
| `playbooks/` | `site.yml` runs everything: host → storage → backup → containers → apps. Also `installer.yml`, `discover.yml` (read-only hardware report), `restore.yml` |
| `roles/` | `pve_base`, `pve_network`, `pve_storage`, `pve_backup` (host); `lxc`, `guest_base`, `docker` (containers); `compose_app` (apps) |
| `apps/` | app catalog: Immich, Plex, Home Assistant, attic, Minecraft, cloudflared, Traefik |
| `filter_plugins/` | `pct` config diff, idmap and `.env` quoting (unit-tested) |
| `scripts/drift-check.sh` | nightly "would anything change?" check |
| `tests/` | unit, render and guard tests run by `make check` and CI |
| `inventories/example/` | every variable, documented, with example values |
| `installer/` | Proxmox automated-installer answer file |
| `docs/` | [bootstrap](docs/bootstrap.md), [private inventory](docs/private-inventory.md), [operations](docs/operations.md), [restore](docs/restore.md), [testing](docs/testing.md), [decisions](docs/decisions/) |
| `mikrotik/`, `tofu/` | stubs for later |

## Status

All six milestones are built and pass CI; see [PLAN.md](PLAN.md). Roles that
touch a real host have not yet run against one: test them in a throwaway
Proxmox VM first ([docs/testing.md](docs/testing.md)).
