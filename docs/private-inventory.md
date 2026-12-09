# Private inventory

This repo holds code and an example inventory only. Your real values live in a
separate **private** git repo, for example:

```
homeserver-private/
├── .sops.yaml                      # from .sops.yaml.example, with your age key
└── inventory/
    ├── hosts.yml
    ├── host_vars/pve.yml
    └── group_vars/all/
        ├── main.yml
        ├── secrets.sops.yml        # encrypted with sops
        └── apps/*.yml              # app_<name> overrides (optional)
```

Start by copying `inventories/example/` and replacing every value.

## Secrets

1. Create an age key: `age-keygen -o ~/.config/sops/age/keys.txt`.
   Back it up **outside the server** (password manager). Without it the
   secrets cannot be decrypted, including during a restore.
2. Put your public key in `.sops.yaml` in the private repo.
3. `sops inventory/group_vars/all/secrets.sops.yml` to create and edit it.

The `community.sops.sops` vars plugin (enabled in `ansible.cfg`) decrypts
`*.sops.yml` files in `group_vars`/`host_vars` automatically.

`secrets.sops.yml.example` lists every secret with its expected format.
Playbooks check formats before using them (for example, the Immich database
password must be letters and digits), and refuse the `CHANGE-ME` placeholder.

## Apps

Each container's `apps:` list names folders of `apps/`. To change an app's
defaults, define `app_<name>` in `group_vars/all/apps/<name>.yml`; it is
merged over `apps/<name>/app.yml`. Lists replace, they do not append:

```yaml
app_attic:
  drives:
    - { name: files, path: /mnt/drives/files }
    - { name: photos, path: /mnt/drives/photos }
```

Non-secret settings the apps need: `lan_domain`, `proxy_routes`,
`traefik_acme_email`.

## Host keys

Ansible reaches containers through the host with `pct` (paramiko), which
checks `~/.ssh/known_hosts` like `ssh` does. Connect once with
`ssh root@<host> true` after every reinstall (remove the old key with
`ssh-keygen -R <host>` first).

## Running

Pass the private inventory with `-i`; this repo's `ansible.cfg` still applies
when you run from this repo's root:

```sh
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml
```

Or point `ANSIBLE_INVENTORY` at it to drop the `-i`.
