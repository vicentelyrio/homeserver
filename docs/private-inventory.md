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
        └── apps/*.yml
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

## Running

Pass the private inventory with `-i`; this repo's `ansible.cfg` still applies
when you run from this repo's root:

```sh
ansible-playbook -i ../homeserver-private/inventory playbooks/site.yml
```
