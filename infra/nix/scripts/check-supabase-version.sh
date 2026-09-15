#!/usr/bin/env nix-shell
#! nix-shell -i bash -p coreutils gawk gnused git

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
flake_file="${1:-$script_dir/../flake.nix}"
repository_url="${SUPABASE_REPOSITORY_URL:-https://github.com/supabase/supabase.git}"

if [[ ! -r "$flake_file" ]]; then
  printf 'Cannot read Nix flake: %s\n' "$flake_file" >&2
  exit 1
fi

# Keep this in sync with the self-hosted ref format used by infra/nix/flake.nix.
configured_version="$(
  sed -nE 's#.*self-hosted(%2F|/)(v[0-9]+(\.[0-9]+)+).*#\2#p' "$flake_file" |
    head -n 1
)"
if [[ ! "$configured_version" =~ ^v[0-9]+(\.[0-9]+)+$ ]]; then
  printf 'Could not find a self-hosted Supabase version in %s\n' "$flake_file" >&2
  exit 1
fi

if ! remote_refs="$(git ls-remote --tags --refs "$repository_url" 2>/dev/null)"; then
  printf 'Could not query Supabase release tags from %s\n' "$repository_url" >&2
  exit 1
fi

# Supabase publishes the coordinated Docker Compose releases as
# self-hosted/v* tags. This follows the same tag discovery used by the
# upstream self-hosting setup script.
latest_version="$(
  printf '%s\n' "$remote_refs" |
    sed 's#^[^[:space:]]*[[:space:]]refs/tags/##' |
    awk '/^self-hosted\/v[0-9]/ { sub(/^self-hosted\//, ""); print }' |
    sort -V |
    tail -n 1
)"
if [[ -z "$latest_version" ]]; then
  printf 'No self-hosted Supabase release tags were found at %s\n' "$repository_url" >&2
  exit 1
fi

printf 'Supabase self-hosted release: configured %s; latest %s (%s)\n' \
  "$configured_version" "$latest_version" "$flake_file"

if [[ "$configured_version" == "$latest_version" ]]; then
  printf 'Status: up to date.\n'
elif [[ "$(printf '%s\n' "$configured_version" "$latest_version" | sort -V | tail -n 1)" == "$latest_version" ]]; then
  printf 'Note: update available; change the self-hosted ref in flake.nix to %s, then run:\n' \
    "$latest_version"
  printf '  nix flake update supabase --flake ./infra/nix\n'
else
  printf 'Note: the configured version is newer than the latest tag returned by Supabase.\n'
fi
