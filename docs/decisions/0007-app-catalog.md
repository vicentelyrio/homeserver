# 0007: One compose_app role and an app catalog

**Status:** accepted (2026-12-08). Replaces the planned `app_immich` role.

**Context.** Seven apps run as Docker Compose projects. They differ in
images, files and backup needs, not in how they are deployed. Immich looked
special only because of its database dump.

**Decision.** Each app is a folder in `apps/` (`app.yml` defaults,
`compose.yaml.j2`, extra templates). The `compose_app` role deploys whichever
apps a container lists, merging the inventory's `app_<name>` over the
defaults. Backup needs are data: `backup.pre`/`backup.post` commands run in
the container with `pct exec`, optionally saving their output as a dump on
the host. Secrets only go to `.env` (single-quoted, read literally), never to
`compose.yaml`. Apps that change user files declare `drives`, which may
never map into `appdata/` or `backups/`.

**Consequences.** Adding an app is adding a folder. Every app is rendered and
checked in CI with the example inventory. An app that needs logic beyond
templates and hooks would need its own role again.
