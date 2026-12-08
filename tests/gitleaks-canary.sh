#!/usr/bin/env bash
# Proves gitleaks blocks secrets: generates fake secrets at runtime (never
# committed), expects gitleaks to flag them, and expects a clean file to pass.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="${GITLEAKS_IMAGE:-ghcr.io/gitleaks/gitleaks:v8.30.1}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

rand() { LC_ALL=C tr -dc "$1" </dev/urandom | head -c "$2"; }

# gitleaks exits with LEAK_RC when it finds leaks; any other non-zero code is
# a tooling error and must fail the test, not count as a detection.
LEAK_RC=42

run_gitleaks() {
  local dir="$1"
  if command -v gitleaks >/dev/null 2>&1; then
    gitleaks dir --no-banner --exit-code "$LEAK_RC" --config "$repo_root/.gitleaks.toml" --redact "$dir"
  else
    docker run --rm -v "$repo_root/.gitleaks.toml:/config.toml:ro" -v "$dir:/scan:ro" \
      "$image" dir --no-banner --exit-code "$LEAK_RC" --config /config.toml --redact /scan
  fi
}

# Prints the exit code of a gitleaks scan without tripping `set -e`.
scan_rc() { local rc=0; run_gitleaks "$1" >/dev/null 2>&1 || rc=$?; echo "$rc"; }

mkdir -p "$work/dirty" "$work/clean"
{
  echo "aws_access_key_id: AKIA$(rand 'A-Z2-7' 16)"
  echo "rustic_password: AGE-SECRET-KEY-1$(rand '0-9A-Z' 58)"
} >"$work/dirty/secrets.yml"
printf 'rustic_password: "CHANGE-ME"\npve_host_ip: 192.0.2.10\n' >"$work/clean/vars.yml"

fail=0
rc="$(scan_rc "$work/dirty")"
case "$rc" in
  "$LEAK_RC") echo "ok: planted secrets detected" ;;
  0) echo "FAIL: gitleaks did not detect the planted secrets"; fail=1 ;;
  *) echo "FAIL: gitleaks errored (exit $rc) scanning planted secrets"; fail=1 ;;
esac
rc="$(scan_rc "$work/clean")"
case "$rc" in
  0) echo "ok: placeholder file passes" ;;
  "$LEAK_RC") echo "FAIL: gitleaks flagged a placeholder-only file"; fail=1 ;;
  *) echo "FAIL: gitleaks errored (exit $rc) scanning the placeholder file"; fail=1 ;;
esac
exit "$fail"
