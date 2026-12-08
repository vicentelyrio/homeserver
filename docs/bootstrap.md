# Bootstrap: bare metal → ready for Ansible

> Completed in milestone 2. Outline:

1. Get the OS disk's serial: boot the PVE ISO's debug shell and run
   `proxmox-auto-install-assistant device-info`.
2. Put it in `installer_disk_filter` in your private inventory.
3. Render `answer.toml` (`playbooks/installer.yml`) and build the ISO with
   `proxmox-auto-install-assistant prepare-iso`.
4. Boot it. The install is unattended; root gets your SSH key.
5. Run `playbooks/site.yml` from your controller.
