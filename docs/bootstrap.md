# Bootstrap: bare metal → ready for Ansible

The Proxmox automated installer does the install from an answer file that
Ansible renders. After it reboots, root accepts your SSH key and nothing else
is manual.

## 0. Before you start

- Your private inventory exists (docs/private-inventory.md) and `sops -d` works.
- The data arrays are untouched by everything below. The installer only wipes
  the disk matched by `installer_disk_filter`, which must be a serial or WWN.
- If you want to be extra careful, unplug the data disks during the install.

## 1. Identify the OS disk and NIC

Boot the stock Proxmox VE 9 ISO on the server and choose **Advanced Options →
Install Proxmox VE (Terminal UI, Debug Mode)**. At the first shell prompt:

```sh
proxmox-auto-install-assistant device-info -t disk     # find the OS disk's ID_SERIAL
proxmox-auto-install-assistant device-info -t network  # find the NIC's ID_NET_NAME
proxmox-auto-install-assistant device-match disk ID_SERIAL='<serial>'  # must list exactly one disk
```

Reboot out of the installer without installing.

## 2. Fill the inventory

In the private inventory:

- `host_vars/<host>.yml`: `installer_disk_filter` (e.g. `ID_SERIAL: <serial>`),
  `installer_nic_filter`, `pve_fqdn`, `pve_host_ip`, `pve_gateway`, `pve_dns`,
  `installer_filesystem`.
- `secrets.sops.yml`: `installer_root_password_hash` from
  `mkpasswd -m sha-512` (package `whois` on Debian, `mkpasswd` on macOS via Homebrew).
  The root password is for the web UI and console only; SSH is key-only.

## 3. Render the answer file and build the ISO

```sh
ansible-playbook -i <private-inventory> playbooks/installer.yml
installer/build-iso.sh ~/Downloads/proxmox-ve_9.x.iso installer/out/<host>/answer.toml
```

The playbook refuses to render if the disk filter could match more than one
disk. `build-iso.sh` runs `validate-answer` and `prepare-iso` inside a
Debian 13 container (Docker or Podman), so it works from macOS or Linux.

The output ISO contains the password hash: write it to a USB stick and delete
it, and never share it.

## 4. Install

Write the ISO to a USB stick (`dd`, or balenaEtcher on macOS), boot the server
from it and select **Automated Installation** (it is the default after a
countdown). The server installs, reboots and comes up at `pve_host_ip`.

## 5. First Ansible run

```sh
ssh root@<pve_host_ip> true     # accept the new host key
ansible-playbook -i <private-inventory> playbooks/site.yml --check --diff
ansible-playbook -i <private-inventory> playbooks/site.yml
```

`host.yml` switches APT to the no-subscription repo, installs base packages,
sets timezone and locale, enables Debian security updates and hardens SSH.
`/etc/network/interfaces` is left as the installer wrote it unless
`pve_network_manage: true`.

Until `storage.yml` has run once, `--check` leaves out arrays, mounts and
bind-mount sources (it says so): preview again afterwards.

On a first run, go one playbook at a time and check each before moving on:

1. `host.yml`
2. `discover.yml`, then fill `storage_mounts`; `storage.yml`
3. `backup.yml`. Existing repositories open with your password
   (`rustic -P local snapshots`). A new repository is never created for you:
   run `rustic -P <name> init` yourself, once.
4. `containers.yml`: creates the containers and installs Docker in them
5. `apps.yml`: needs every app secret in SOPS

After that, `site.yml` runs everything in this order, and
[operations.md](operations.md) covers the rest.

## Changing the network later

With `pve_network_manage: true`, the `pve_network` role applies a new
`/etc/network/interfaces` like this:

1. Syntax-checks a staging copy with `ifup --all --syntax-check`.
2. Schedules a rollback (`systemd-run`, `pve_network_rollback_seconds`).
3. Swaps the file in and runs `ifreload -a`.
4. Reconnects; on success cancels the rollback.

If the new config cuts you off, wait for the rollback (5 minutes by default)
and the old config returns. If even that fails, use the physical console.
Do not mix this with network edits in the web UI: the role stops if
`/etc/network/interfaces.new` (pending UI changes) exists.
