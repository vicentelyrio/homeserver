# 0001: Ansible for every layer

**Status:** accepted (2026-12-08)

**Context.** The homelab is one Proxmox node with a handful of containers. We
considered OpenTofu (bpg/proxmox provider) for guests, NixOS, and plain scripts.

**Decision.** Ansible for host, storage, backup, guests and apps. The Proxmox
automated installer (`answer.toml`) covers the install itself.

**Consequences.** One tool the owner already knows. Ansible is not truly
declarative: removing a container from the list does not delete it, so
removal is an explicit `state: absent`. Drift is caught by a scheduled
`--check --diff` run. OpenTofu stays an option for Cloudflare (`tofu/`).
