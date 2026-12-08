# 0002: SOPS + age over ansible-vault

**Status:** accepted (2026-12-08)

**Decision.** Secrets are SOPS-encrypted YAML with age keys, loaded by the
`community.sops.sops` vars plugin.

**Why.** SOPS encrypts values but keeps keys readable, so diffs and reviews
show *which* secret changed. The same files and key work outside Ansible
(`sops -d`). age keys are simple single-line files.

**Consequences.** The controller needs `sops` and `age`. The age private key
must be backed up off the server, or a restore cannot decrypt anything.
Example secrets use a `.sops.yml.example` suffix so the vars plugin skips them.
