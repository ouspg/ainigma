#!/usr/bin/env bash
# Export the tested runtime closure. Nix requires references to be present
# during export, but the VPS can fetch upstream binaries from cache.nixos.org.
set -euo pipefail
umask 077
cache=$RUNNER_TEMP/range-cache
mkdir "$cache"
nix copy --to "file://$cache?compression=zstd&compression-level=1" "$RUNNER_TEMP/range-release"
for info in "$cache"/*.narinfo; do
  if grep -q '^Sig: cache.nixos.org-1:' "$info"; then
    rm -- "$info"
  fi
done
# Different paths may share a NAR.
grep -h '^URL: ' "$cache"/*.narinfo | cut -d' ' -f2 | sort -u > "$RUNNER_TEMP/keep-nars"
(cd "$cache" && comm -23 <(printf '%s\n' nar/* | sort) "$RUNNER_TEMP/keep-nars" | xargs -r rm --)
du -sh "$cache"
