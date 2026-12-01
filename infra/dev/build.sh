#!/bin/sh
# Builds the dev stack's Rust workers incrementally and publishes each binary
# that changed. Runs in the builder image; see README.md.
set -eu

# Always the same package set: cargo unifies dependency features across the
# packages of one build, so a varying set would compile dependencies again in
# other feature combinations. An unchanged package costs only its freshness check.
packages="ainigma-sandbox-worker ainigma-ingress-worker"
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
cargo build --locked "$@"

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
