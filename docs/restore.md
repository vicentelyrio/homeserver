# Restore: dead OS disk → running services

> Completed in milestone 6. Outline:

1. Replace the OS disk; reinstall with the answer file (docs/bootstrap.md).
2. `playbooks/host.yml`, then `playbooks/storage.yml`: arrays are assembled
   and mounted, never recreated.
3. If appdata is lost or damaged, restore it with rustic (hot repo on the
   array, else the cold off-site repo). rustic keeps numeric owners, so the
   shifted UIDs of unprivileged containers survive.
4. `playbooks/containers.yml`, then `playbooks/apps.yml`.
5. Restore databases from the dumps captured by the pre-backup hooks.
