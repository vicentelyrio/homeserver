# Per-app overrides

One file per app (`attic.yml`, `minecraft.yml`, ...) defining `app_<name>`,
merged recursively over the catalog defaults in `apps/<name>/app.yml`.
Only set what differs; secrets stay in `secrets.sops.yml`.
