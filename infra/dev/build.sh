#!/bin/bash
# Builds the dev stack's Rust workers incrementally and publishes each binary
# that changed. Runs in the builder image; see README.md.
set -euo pipefail

if [[ ${1:-} == watch ]]; then
  # Take the snapshot *before* each build. Changes made while Cargo runs
  # trigger another pass, including during the handoff from the initial build.
  previous=
  child=
  trap 'if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || true; fi; exit 0' TERM INT
  echo "Watching Rust sources and SQLx metadata"
  while true; do
    snapshot=$(find . -ignore_readdir_race -type f \
      \( ! -path './cyber-range/*' -o -name chat-guide.json \) -printf '%p %i %T@ %s\0' | sha256sum)
    if [[ $snapshot != "$previous" ]]; then
      previous=$snapshot
      timeout --kill-after=5 600 "$0" &
      child=$!
      if ! wait "$child"; then
        echo "Rebuild failed. Keeping running services until the next edit." >&2
      fi
      child=
    fi
    sleep 1
  done
fi

packages="ainigma-sandbox-worker ainigma-ingress-worker"
if [ "${AINIGMA_DEV_MODE:-teaching}" = range ]; then
  packages="$packages ainigma-artifact-builder ainigma-range-api"
fi
bin_dir=/opt/ainigma/bin
limit_gib="${AINIGMA_DEV_TARGET_LIMIT_GIB:-10}"

# Incremental output only grows, mostly when dependencies change; past the
# limit, start this build from a clean target directory.
if [ -d "$CARGO_TARGET_DIR" ]; then
  used_gib=$(du -s --block-size=1G "$CARGO_TARGET_DIR" | cut -f1)
  if [ "$used_gib" -gt "$limit_gib" ]; then
    echo "build output is ${used_gib} GiB (limit ${limit_gib} GiB); cleaning it first"
    rm -rf "$CARGO_TARGET_DIR"
  fi
fi

set --
for package in $packages; do
  set -- "$@" --package "$package"
done
cargo build --locked --features ainigma-sandbox-worker/dev-podman "$@"
if [ "${AINIGMA_DEV_MODE:-teaching}" = range ]; then
  packages="$packages ainigma-range-gateway"
fi

# Publish only changed binaries, each by an atomic rename: a worker restarts
# exactly when its own binary changes, and never sees a partial file.
for package in $packages; do
  built="$CARGO_TARGET_DIR/debug/$package"
  published="$bin_dir/$package"
  if ! cmp -s "$built" "$published"; then
    cp "$built" "$published.new"
    chmod 0755 "$published.new"
    mv -f "$published.new" "$published"
    echo "published $package"
  fi
done
