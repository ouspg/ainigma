#!/bin/bash
# Builds the dev stack's Rust workers incrementally and publishes each binary
# that changed. Compose mounts the development shell's Nix toolchain.
set -euo pipefail

if [[ ${1:-} == watch ]]; then
  # Queue edits during compilation and collapse bursts from editor saves.
  # Recheck once on startup to catch edits since the one-shot build.
  { echo start; inotifywait -qmre close_write,move,create,delete --format '%w%f' \
      crates .sqlx cyber-range/client/src apps/range-web/src/lib/pricing; } |
    while IFS= read -r _; do
      while IFS= read -rt 0.3 _; do :; done
      if ! timeout --kill-after=5 600 /bin/bash "$0"; then
        echo 'Rebuild failed. Keeping the last successful binaries.' >&2
      fi
    done
  exit 0
fi

target="${AINIGMA_RUST_CACHE:?}/target"
if [ "${CARGO_HOME:-}" != "$AINIGMA_RUST_CACHE/cargo" ] || [ "${CARGO_TARGET_DIR:-}" != "$target" ] ||
   [ "${CARGO_BUILD_TARGET_DIR-$target}" != "$target" ] ||
   [ "${CARGO_BUILD_BUILD_DIR-$target}" != "$target" ]; then
  echo "Use the managed Cargo cache mounts for the development builder" >&2
  exit 2
fi

packages="ainigma-sandbox-worker ainigma-ingress-worker"
if [ "${AINIGMA_DEV_MODE:-teaching}" = range ]; then
  packages="$packages ainigma-artifact-builder ainigma-range-api ainigma-range-proxy"
fi
bin_dir=/opt/ainigma/bin

# Exclude host builds and cleanup until all binaries have been published.
exec 8</cargo-usage
flock -w 540 8

# Use the host checkout's exact fingerprint for workspace crates.
case "${AINIGMA_DEV_WORKSPACE:-}" in
  ""|*[!0-9a-f]*) echo "Missing or invalid workspace key" >&2; exit 2 ;;
esac
export RUSTC_WORKSPACE_WRAPPER="$CARGO_HOME/wrappers/$AINIGMA_DEV_WORKSPACE/env"

set --
for package in $packages; do
  set -- "$@" --package "$package"
done
cargo build --frozen --features ainigma-sandbox-worker/dev-podman "$@"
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
