#!/usr/bin/env bash
# Validates answer.toml and embeds it into a Proxmox VE ISO, using a throwaway
# Debian 13 container so it works from macOS or any Linux with Docker/Podman.
#
#   installer/build-iso.sh <proxmox-ve_9.x.iso> <answer.toml> [output.iso]
set -euo pipefail

iso="$(realpath "$1")"
answer="$(realpath "$2")"
out="$(realpath -m "${3:-${iso%.iso}-auto.iso}")"
engine="${CONTAINER_ENGINE:-$(command -v docker || command -v podman)}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$answer" "$work/answer.toml"

"$engine" run --rm \
  -v "$iso:/in/source.iso:ro" -v "$work:/work" \
  debian:trixie bash -euo pipefail -c '
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends ca-certificates curl >/dev/null
    curl -fsSL -o /usr/share/keyrings/proxmox-archive-keyring.gpg \
      https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
    cat >/etc/apt/sources.list.d/proxmox.sources <<SRC
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SRC
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends proxmox-auto-install-assistant xorriso >/dev/null
    proxmox-auto-install-assistant validate-answer /work/answer.toml
    proxmox-auto-install-assistant prepare-iso /in/source.iso \
      --fetch-from iso --answer-file /work/answer.toml --output /work/auto.iso
  '
mv "$work/auto.iso" "$out"
echo "Wrote $out. It contains your root password hash: do not share it."
