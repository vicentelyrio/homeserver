# App catalog

One folder per app, deployed by the `compose_app` role into every container
whose `apps:` list names it. Adding an app means adding a folder; no role code.

| File | Purpose |
|---|---|
| `app.yml` | Defaults: images (pinned by digest, `# renovate:` comments), `data_dir`, `settings`, `env`, `dirs`, `files`, `drives`, `required`, `backup` |
| `compose.yaml.j2` | The Compose file, templated with `compose_app_cfg` |
| other `*.j2` | Extra files listed in `files` |

Override anything per inventory with a dict named `app_<name>` (merged
recursively), e.g. `app_minecraft: {settings: {whitelist: [alice]}}`.

Keys in `app.yml`:

- `images.<key>`: `repo` and `tag` (`<version>@sha256:<digest>`).
- `data_dir`: the app's bind mount inside the container (`containers[].mounts`).
- `env`: written to `.env`, every value single-quoted (Compose reads it
  literally: no `$` escaping needed). Secrets go here, never in `compose.yaml`.
- `dirs`: subdirs of `data_dir` created if missing (`owner`, `group`, `mode`).
  Existing dirs are never chowned.
- `files`: `{src, dest, base: project|data, mode, force, restart}`. `force: false`
  writes once; `restart: false` skips the restart on change.
- `drives`: `{name, path}` user-file folders the app may modify. Refused if the
  path is not a bind mount or maps into `appdata/` or `backups/` on the host.
- `required`: `{name, value, match}` checks, e.g. secrets set and well-formed.
- `backup.pre` / `backup.post`: commands run inside the container (`pct exec`)
  around the nightly rustic backup. With `stdout: <file>[.gz]` the output is
  saved to `<compose_app_dumps_root>/<app>/<file>` on the host. For a live SQLite
  database use `sqlite: <path>` with `stdout: <file>` instead of `run`: it saves a
  consistent copy while the app keeps running.
