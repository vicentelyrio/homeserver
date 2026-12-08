# 0006: Unattended install from a rendered answer file

**Status:** accepted (2026-12-08)

**Decision.** `playbooks/installer.yml` renders `answer.toml` from inventory
vars on the controller; `installer/build-iso.sh` embeds it into the ISO
(`--fetch-from iso`).

- **Disk filter:** must use `ID_SERIAL`, `ID_SERIAL_SHORT` or `ID_WWN` with a full
  value, and `filter-match = "all"`. Globs and model-only matches are refused:
  the array disks may share the OS disk's model, and the installer wipes every
  disk that matches.
- **No first-boot hook.** `root-ssh-keys` in the answer file already does the
  only thing the hook was for. Everything else is Ansible, run from the
  controller.
- **Root password** is set as a crypt hash (`root-password-hashed`) from SOPS.
- **No subscription-nag patch.** It patches a JavaScript file that changes
  between PVE releases, breaks on updates, and cannot be verified without a
  host; it was dropped instead of shipped untested.

**Consequences.** Reinstalling is "render, build ISO, boot". The ISO holds the
password hash and must be treated as a secret.
