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

Controller requirements: Python ≥ 3.13, `sops`, `age`, and Docker or
`gitleaks` for the leak checks.

```sh
make setup          # venv, Python deps, collections, pre-commit hooks
. .venv/bin/activate
make check          # lint, syntax-check, gitleaks canary

# Against your real server, with your private inventory:
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml --check --diff
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml
```

## Layout

| Path | What |
|---|---|
| `playbooks/` | `site.yml` runs everything: host → storage → backup → containers → apps |
| `roles/` | one role per concern (see [PLAN.md](PLAN.md)) |
| `inventories/example/` | every variable, documented, with example values |
| `installer/` | Proxmox automated-installer answer file |
| `docs/` | bootstrap, private inventory, restore, testing, decisions (ADRs) |
| `mikrotik/`, `tofu/` | stubs for later |

## Status

Work proceeds in milestones; see [PLAN.md](PLAN.md).
