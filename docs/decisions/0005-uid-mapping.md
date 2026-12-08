# 0005: Explicit UID/GID mapping for bind mounts and devices

**Status:** accepted (2026-12-08)

**Context.** Unprivileged containers shift IDs: uid 0 inside is 100000 on the
host. A process running as uid 999 in a Docker container in the LXC writes
files owned by 100999 on the host.

**Decision.** Each app declares the uid/gid its data must be owned by inside
the container; roles create host directories owned by `100000 + id`. Device
passthrough uses `devN: <path>,gid=<gid>` with the container's group id.

**Consequences.** First start works without permission errors. rustic keeps
numeric owners, so restores keep the mapping. No recursive chown ever runs on
`protected_paths`.
