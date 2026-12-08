# 0004: Docker inside unprivileged LXC

**Status:** accepted (2026-12-08)

**Context.** Proxmox recommends running Docker in a VM. Plex needs the iGPU for
QuickSync; sharing an iGPU with a VM needs full passthrough or SR-IOV.

**Decision.** Docker runs in unprivileged LXC containers with `nesting=1`
(plus `keyctl=1` if an image needs it). Which apps share a container is an
inventory choice (`apps:` list).

**Consequences.** iGPU sharing is a device entry. Some images may hit LXC
limits (AppArmor, overlayfs); these are fixed per container in vars. Each
container is a Docker install to patch, which argues for grouping related
apps.
