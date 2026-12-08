# 0003: Manage containers with `pct` over SSH, not the Proxmox API

**Status:** accepted (2026-12-08)

**Context.** The original plan used `community.proxmox` API modules with a
least-privilege API token. Proxmox only lets `root@pam` set bind mount points
with a host path (`mpN: /host/path,...`) and device passthrough (`devN`). An
API token authenticates as `user@realm!tokenid`, even when the user is root,
and is refused. Every container here needs bind mounts; some need `/dev/dri`.

**Decision.** No API user or token. The `lxc` role runs `pct create` / `pct
set` on the host over the root SSH connection Ansible already has, after
comparing desired settings with `pct config`. Tasks inside containers use the
`community.proxmox.proxmox_pct_remote` connection plugin (paramiko, then
`pct exec`), so guests need no SSH server.

**Consequences.** One fewer secret, no false sense of least privilege (Ansible
has root anyway). The role owns its idempotency logic and needs tests for it.
Verify early (M4): template path form accepted by `pct create`
(`local:vztmpl/<name>` vs a full path).
