# Plan: Proxmox homelab provisioning with Ansible

This replaces the original handoff. Changes from it, and why, are recorded in
`docs/decisions/`.

## Goal

A **public, generic, reusable** Ansible repo that rebuilds a single-node
Proxmox VE homelab from bare metal: unattended install, host config, storage
mounts, backups, LXC containers and Docker apps inside them.

The repo holds **no personal environment**: no real IPs, domains, emails, bucket
names, disk serials or secrets. The owner supplies all of that through a
separate private inventory passed with `-i`. Everything here uses example values
(RFC 5737 IPs such as `192.0.2.0/24`, `example.com`, placeholder serials).

## The recipe, layer by layer

| Layer | What | How |
|---|---|---|
| 0. Install | ISO → booted PVE with root SSH key | Proxmox automated installer, `answer.toml` rendered from vars (ADR 0006) |
| 1. Host | repos, packages, SSH, network | Ansible roles `pve_base`, `pve_network` |
| 2. Storage | assemble mdadm, fstab, base dirs | Ansible role `pve_storage` + read-only `discover.yml` |
| 3. Backup | rustic (+ optional vzdump) | Ansible role `pve_backup` |
| 4. Guests | LXC create/update, mounts, devices | Ansible role `lxc`, driving `pct` over SSH |
| 5. Apps | Docker + compose apps | roles `docker`, `compose_app`, `app_immich` |

Ansible runs **from the controller** (macOS or Linux), never from the server, so
SOPS keys and secrets never live on the host.

## Hard constraints

- **No secrets in git, ever.** SOPS with age for secrets. `gitleaks` runs in
  pre-commit and CI, and a canary test proves it blocks a planted secret.
  Example files hold placeholders only and use a non-loadable suffix
  (`*.sops.yml.example`) so the SOPS vars plugin never tries to decrypt them.
- **Never create, modify or wipe disks or arrays.** `pve_storage` only runs
  `mdadm --assemble --scan` when arrays are not active, writes `mdadm.conf`,
  mount points and fstab entries. The installer's disk filter must be a serial
  or WWN with no wildcards; rendering refuses anything looser (ADR 0006).
- **App data never lives in a container rootfs.** Every app's state is a bind
  mount from host storage (`{{ data_root }}/appdata/<app>`). Losing the OS disk
  costs only a reinstall and a playbook run.
- **Idempotent and `--check`/`--diff` safe.** A second run reports no changes.
  Tasks that act inside containers that may not exist yet are guarded for
  check mode.
- **Verify before pinning.** Collections, Python deps, tools, Docker images and
  templates are looked up and pinned. Docker images are pinned by tag **and
  digest**. Renovate keeps pins current.
- Target: Proxmox VE 9 (Debian 13 trixie), no-subscription repo. Remote user is
  root (no sudo on the host).

## Decisions (each has an ADR)

1. **Ansible for every layer**, not OpenTofu or NixOS. Single node, a handful of
   guests, and the owner already uses Ansible. (ADR 0001)
2. **SOPS + age, not ansible-vault**: diffable keys, editor tooling, the same
   key works outside Ansible. (ADR 0002)
3. **`pct` over SSH, no Proxmox API user or token.** Only `root@pam` may set
   bind mounts (`mpN` with a host path) and devices (`devN`); an API token,
   even root's, is refused. Ansible already has root SSH, so a token would add a
   secret without reducing privilege. The `lxc` role computes desired config,
   compares it with `pct config` and only calls `pct create/set` on a
   difference. Tasks inside containers use the
   `community.proxmox.proxmox_pct_remote` connection plugin (paramiko + `pct`,
   no SSH server in guests). (ADR 0003)
4. **Docker inside unprivileged LXC**, not a Docker VM: iGPU sharing for
   QuickSync is simple in LXC and impractical in a VM without SR-IOV. Needs
   `nesting=1` (and `keyctl=1` where an image needs it). (ADR 0004)
5. **UID mapping is explicit.** Unprivileged containers shift IDs by 100000.
   App dirs on the host are created owned by `100000 + <uid inside container>`,
   set per app in vars. `/dev/dri` passthrough uses `devN: ...,gid=<gid>` with
   the container's `render` gid. (ADR 0005)
6. **cloudflared runs as a compose app in the `edge` LXC**, never on the
   hypervisor. Tunnel routes are managed in Cloudflare (later: `tofu/`).
7. **Containers carry an `apps:` list.** One app per LXC or a group per LXC
   (e.g. Plex with *arr apps sharing a media mount) is an inventory choice, not
   a code change.
8. **Every app is a catalog entry** (`apps/<name>/`: `app.yml`, `compose.yaml.j2`,
   extra templates), deployed by one `compose_app` role. Immich included:
   its DB dump is a generic backup hook, so no `app_immich` role is needed.
   Inventory overrides per app via `app_<name>`. (ADR 0007)
9. **Immich starts fresh on the latest release** (v3.4.2). No DB adoption mode.
   A pre-backup `pg_dumpall` hook writes a gzipped dump on the host; rustic backs
   up the dump, not the live data dir. The compose file follows the release's
   `docker-compose.yml`. Plex is `lscr.io/linuxserver/plex`.
10. **`.env` values are single-quoted** (Compose treats single-quoted dotenv
    values literally), via a filter that also handles embedded `'`. This
    replaces `$` → `$$` escaping. A test covers Argon2-style hashes.
11. **Backups:** rustic is the real backup, to two independent repos named
    `local` (on the RAID) and `offsite` (S3). A repo can be rustic "hot/cold"
    (`repo_hot`: data in archive storage, metadata also in a standard bucket),
    with `cleanup: false` so nothing is forgotten or pruned there. Sources: `appdata`, user files, DB dumps,
    `/etc/pve`, `/etc/network/interfaces`, a `sqlite3 .backup` of `config.db`.
    The rustic config is not a source: the private inventory is its backup.
    Repos are never initialised automatically, and a local repo inside a
    source is refused. Pre/post hooks are `run-parts` dirs that apps add
    scripts to. vzdump is optional and off by default: it never includes bind
    mounts, so it only captures rebuildable rootfs.
12. **`pve_network` is opt-in** (`pve_network_manage: false` by default). When
    enabled: validate, schedule a timed rollback, `ifreload -a`, check
    connectivity, cancel the rollback.
13. **Unattended upgrades are Debian-security only.** PVE packages are only
    upgraded with `apt full-upgrade`, run explicitly. The subscription nag patch
    was dropped (fragile, unverifiable without a host; ADR 0006).
14. **Hardware-agnostic storage.** `mdadm --assemble --scan` needs no array
    config. `playbooks/discover.yml` (read-only) prints `lsblk`/`blkid`/`mdadm`
    data plus a ready-to-paste `storage_mounts` block and installer disk-filter
    candidates.
15. **Drift:** `scripts/drift-check.sh` runs `site.yml --check --diff` from
    the controller and exits 1 when anything would change (2 on failure),
    piping a report to an optional `DRIFT_NOTIFY` command. Scheduling is a
    systemd user timer or cron on the controller (docs/operations.md). Tasks
    that only refresh caches report `ok`, so a clean run is `changed=0`.
16. **Friendly LAN names via Traefik** in the `edge` LXC (replaces Nginx
    Proxy Manager). Official image (no custom build), Cloudflare DNS-01 for a
    wildcard cert `*.<lan_domain>`, routes generated from a `proxy_routes` var
    by the file provider. One public Cloudflare DNS record
    `*.<lan_domain> → <edge LAN IP>` makes the names resolve with no router
    config. Public access stays on Cloudflare Tunnel; LAN traffic never
    hairpins through Cloudflare (which caps uploads at 100 MB, breaking large
    Immich video uploads).
17. **attic** (the owner's file vault, `ghcr.io/vicentelyrio/attic`) is a
    `compose_app` in a `files` LXC. Drives are bind mounts of user-file folders
    on the RAID, read-write. The role refuses drives under `appdata/` or
    `backups/`, so attic can never touch app state or the rustic repo. Its
    `config.toml` is templated (`secure_cookies = true` behind HTTPS).
18. **Minecraft** (Java, vanilla, `itzg/minecraft-server`) is a `compose_app` in
    a `games` LXC. No port forward: players join over **Tailscale** (sidecar
    container, node shared with friends' tailnets), plus `online-mode`,
    whitelist and `enforce-whitelist` as defense in depth. Backup hook uses RCON
    `save-off`/`save-all` before rustic and `save-on` after.
19. **Home Assistant** starts empty as Docker in LXC (`network_mode: host` for
    discovery). Add-ons later become extra services in its compose file;
    nothing is in it yet, so moving to HA OS later costs nothing.

## Repo layout

```
homeserver/
├── README.md
├── PLAN.md
├── Makefile                   # setup, lint, syntax, canary
├── ansible.cfg
├── requirements.yml           # collections, pinned
├── requirements.txt           # controller runtime deps, pinned
├── requirements-dev.txt       # lint/test deps, pinned
├── .sops.yaml.example
├── .pre-commit-config.yaml
├── .yamllint  .ansible-lint  .gitleaks.toml  .gitignore
├── renovate.json
├── .github/workflows/ci.yml   # lint, syntax-check, gitleaks, canary
├── installer/                 # answer.toml template + ISO build docs (M2)
├── inventories/example/
│   ├── hosts.yml
│   ├── group_vars/all/{main.yml,secrets.sops.yml.example,apps/*.yml}
│   └── host_vars/pve.yml
├── playbooks/
│   ├── site.yml               # imports all below, in order
│   ├── installer.yml          # renders answer.toml on the controller (M2)
│   ├── discover.yml           # read-only hardware report (M3)
│   ├── restore.yml            # restore a path from a rustic snapshot (M3)
│   ├── host.yml  storage.yml  backup.yml  containers.yml  apps.yml
├── roles/
│   ├── pve_base  pve_network  pve_storage  pve_backup
│   ├── lxc  guest_base  docker  compose_app
├── apps/                      # app catalog: <name>/{app.yml,compose.yaml.j2,...}
├── filter_plugins/            # lxc_config (pct diff, idmap), dotenv
├── scripts/drift-check.sh     # site.yml --check --diff, alerts on change
├── tests/                     # canary + filter tests
├── mikrotik/README.md         # stub
├── tofu/README.md             # stub (Cloudflare later)
└── docs/
    ├── bootstrap.md           # build USB → boot → run Ansible
    ├── private-inventory.md   # how the private repo plugs in
    ├── operations.md          # drift, updates, common changes, secrets
    ├── restore.md             # dead OS disk → running services
    ├── testing.md             # nested-PVE test VM with loop-device mdadm
    └── decisions/             # ADRs
```

## Inventory contract (documented in `inventories/example`)

- Host: `pve_fqdn`, `pve_host_ip`, `pve_gateway`, `pve_dns`, `pve_bridge`,
  `pve_bridge_port`, `pve_timezone`, `pve_locale`, `pve_network_manage`,
  `pve_network_rollback_seconds`, `pve_base_extra_packages`,
  `ssh_authorized_keys`, `ssh_authorized_keys_exclusive`
- Installer: `installer_disk_filter`, `installer_disk_options`, `installer_filesystem`,
  `installer_network_source`, `installer_nic_filter`, `installer_country`,
  `installer_keyboard`, `installer_mailto`, `installer_root_password_hash` (SOPS);
  reuses `pve_fqdn`, `pve_timezone`, `ssh_authorized_keys`
- Storage: `data_root`, `media_root`, `storage_mounts` (list of
  `{uuid, path, fstype, opts}`; `nofail` always added), `protected_paths`,
  `pve_storage_dirs`
- Containers: `lxc_defaults`, `containers` (list: `vmid`, `hostname`, `ip`,
  `cores`, `memory`, `disk`, `mounts`, `devices`, `idmap`, `apps`)
- Backup: `rustic_version`, `rustic_sha256`, `rustic_repos` (by profile name:
  `repository`, `password`, `options`, optional `sources`), `rustic_sources`,
  `rustic_excludes`, `rustic_password` (SOPS), `rustic_s3_*` (SOPS),
  `rustic_schedule`, `rustic_keep_*`, `vzdump_enabled`, `vzdump_storage`,
  `vzdump_keep`, `vzdump_schedule`
- Proxy: `lan_domain`, `proxy_routes` (list of `{name, url}`),
  `cloudflare_dns_api_token` (SOPS)
- Apps: `app_<name>` overrides in `group_vars/all/apps/<app>.yml`,
  `traefik_acme_email`; secrets in SOPS: `cloudflared_token`,
  `attic_owner_password_hash`, `minecraft_rcon_password`, `tailscale_authkey`,
  `plex_claim_token`, `immich_db_password`

## Pinned versions (looked up 2026-12-08)

| What | Version |
|---|---|
| ansible-core | 2.22.1 (controller Python ≥ 3.13) |
| community.proxmox | 2.1.0 |
| community.sops | 2.5.1 |
| community.docker | 5.4.1 |
| community.general | 14.1.0 |
| ansible.posix | 2.2.2 |
| Docker apt key | sha256 pinned, fingerprint 9DC8…CD88; Engine unpinned by default (29.10.1 current) |
| rustic | 0.12.0 (x86_64 musl, sha256 pinned) |
| paramiko | 5.1.0 |
| ansible-lint | 26.11.1 |
| yamllint | 1.38.0 |
| pre-commit | 4.7.0 |
| gitleaks | 8.30.1 |
| sops / age (controller tools) | 3.13.3 / 1.4.0 |
| LXC template | `debian-13-standard_13.6-1_amd64.tar.zst` |

Docker images, pinned by tag + digest in `apps/*/app.yml` (Renovate updates them):

| Image | Tag |
|---|---|
| Immich server / machine-learning | v3.4.2 (valkey 9, postgres 14-vectorchord0.4.3 as in its compose) |
| lscr.io/linuxserver/plex | 1.43.6.11212-fa660d0cd-ls337 |
| home-assistant | 2026.12.1 |
| ghcr.io/vicentelyrio/attic | 0.4.1 |
| itzg/minecraft-server | 2026.12.0-java25 |
| tailscale/tailscale | v1.106.4 |
| cloudflare/cloudflared | 2026.12.0 |
| traefik | v3.8.1 |

## Milestones

Stop after each milestone and summarize what was built and what needs the
owner's input. The order favours getting the owner's server back.

1. **Skeleton.** Layout, `ansible.cfg`, requirements, pre-commit, CI, ADRs for
   decisions already made, doc stubs. Acceptance: lint + syntax-check pass on
   the stub playbooks; the gitleaks canary detects a secret generated at test
   time. **Done.**
2. **Install + host.** `installer/` (answer.toml template with strict disk
   filter, ISO build doc), `pve_base`, `pve_network` (opt-in). Acceptance: lint
   clean; `bootstrap.md` complete; the installer playbook refuses a loose filter.
   **Done** (host roles not yet run against a real host).
3. **Storage + backup.** `discover.yml`, `pve_storage`, `pve_backup` (rustic,
   hooks, timers, restore tasks). Acceptance: in the nested-PVE test VM, assemble
   is skipped when arrays are active and never creates arrays; rustic timer
   renders; a restore round-trip works. **Built**: CI-level tests pass; the
   VM test in docs/testing.md is pending (needs a hypervisor). The LXC
   template download moved to the `lxc` role (M4).
4. **Containers.** `lxc` (pct, idmap, devices), `docker`. Acceptance: two
   example containers created; a second run reports no changes. **Built**:
   the pct diff logic is a filter plugin with unit tests (a second run against
   the config `pct create` produces is a no-op); `guest_base` and `docker`
   run inside guests via `proxmox_pct_remote`. Real-host run pending.
5. **Apps.** `compose_app` (+ dotenv filter and tests) and the `apps/`
   catalog: Immich, Plex, Home Assistant, attic, Minecraft (+ Tailscale),
   cloudflared, Traefik. Renovate config. **Built**: every app renders from the
   example inventory, images are digest-pinned, and `docker compose config`
   reads the `.env` back literally. Real-host run pending.
6. **Docs.** `restore.md` end to end, `testing.md`, drift check. **Done**:
   `scripts/drift-check.sh` (+ parser test), `docs/operations.md`, README,
   bootstrap and private-inventory docs updated.

## Open items for the owner

- **First real run.** Nothing has run against a Proxmox host yet. Do the
  nested-VM test in docs/testing.md, or go one playbook at a time on the real
  host (docs/bootstrap.md, "First Ansible run").
- **RAID and old backups.** When the RAID is reachable: `discover.yml`, fill
  `storage_mounts`, point `rustic_repos.local` at the existing repository,
  and confirm `rustic -P local snapshots` / `-P offsite snapshots` open with
  the surviving password.
- **Private inventory values.** IPs, `lan_domain`, `traefik_acme_email`,
  Minecraft whitelist, the uid owning user files (attic `idmap`), and every
  secret in `secrets.sops.yml.example`.
- **Backup alerts.** Failures only show in the journal. Decide on a channel
  (mail, ntfy, Healthchecks.io) and add `OnFailure=` to the backup units.
- **Check on first run:** the rustic exclude form (`!**/<path>`, confirm with
  `rustic -P local backup --dry-run`), `pct set --delete` with a list, Docker
  inside LXC after containerd/runc updates, Tailscale's `/dev/net/tun`.
