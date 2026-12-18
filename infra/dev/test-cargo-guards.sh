#!/usr/bin/env bash
# Run with a private HOME. Never touch the developer's registry or build outputs.
set -euo pipefail
scratch=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home"
unset CARGO_HOME CARGO_TARGET_DIR CARGO_BUILD_TARGET_DIR CARGO_BUILD_BUILD_DIR \
  AINIGMA_RUST_CACHE AINIGMA_DEV_TARGET_LIMIT_GIB
root=$HOME/.cache/ainigma/rust
target=$root/target
lock=$root/locks/usage
export AINIGMA_DEV_WORKSPACE
AINIGMA_DEV_WORKSPACE=$(printf %s "$PWD" | sha256sum | cut -c1-24)

# A successful stand-in makes sure rejected arguments fail before reaching Cargo.
export AINIGMA_CARGO
AINIGMA_CARGO=$(type -P true)
reject() {
  if "$@" >"$scratch/out" 2>&1 || ! grep -q 'ainigma cargo:' "$scratch/out"; then
    echo "Expected the cache guard to reject $*" >&2
    cat "$scratch/out" >&2
    exit 1
  fi
}

for key in CARGO_HOME CARGO_TARGET_DIR CARGO_BUILD_TARGET_DIR CARGO_BUILD_BUILD_DIR AINIGMA_RUST_CACHE; do
  reject env "$key=$scratch/redirect" cargo build
done
for limit in 0 65537 '' -1 1+1; do
  reject env AINIGMA_DEV_TARGET_LIMIT_GIB="$limit" cargo build
done

# Concurrent initialization must produce a single usable lock and wrapper.
pids=()
for _ in {1..4}; do AINIGMA_DEV_WORKSPACE=stale cargo version & pids+=("$!"); done
for pid in "${pids[@]}"; do wait "$pid"; done
wrapper=$root/cargo/wrappers/$AINIGMA_DEV_WORKSPACE/env
[[ $(readlink "$wrapper") == /usr/bin/env ]]
# shellcheck disable=SC2016 # Inspect the environment after exec.
AINIGMA_CARGO=$(command -v bash) cargo -ec '
  [[ $CARGO_TARGET_DIR == "$CARGO_BUILD_TARGET_DIR" && $CARGO_TARGET_DIR == "$CARGO_BUILD_BUILD_DIR" ]]
  [[ $RUSTC_WORKSPACE_WRAPPER == "$CARGO_HOME/wrappers/$AINIGMA_DEV_WORKSPACE/env" ]]
  [[ $CLIPPY_CONF_DIR == "$PWD" ]]
  flock -sn "$AINIGMA_RUST_CACHE/locks/usage" true
  if flock -xn "$AINIGMA_RUST_CACHE/locks/usage" true; then exit 1; fi
'
flock -xn "$lock" true

cargo metadata --target-dir "$target" --build-dir="$target" -- --target-dir elsewhere --config bad
reject cargo build --target-dir=target
reject cargo check --build-dir "$scratch/other"
reject cargo check --config
reject cargo check --config 'build."target-dir"="target"'
reject cargo check --config 'build.rustc-workspace-wrapper="other"'
reject cargo check --config 'include=["elsewhere.toml"]'
reject cargo check --config 'broken TOML'
printf 'token = "private-test-value\n' >"$scratch/broken.toml"
reject cargo check --config "$scratch/broken.toml"
if grep -q 'private-test-value' "$scratch/out"; then exit 1; fi
cargo metadata --config='net.offline=true'
printf '[build]\nbuild-dir = "other"\n' >"$scratch/custom config.toml"
reject cargo build --config="$scratch/custom config.toml"
printf '[build]\ntarget-dir = "%s"\n' "$target" >"$scratch/custom config.toml"
cargo metadata --config "$scratch/custom config.toml"

chmod 755 "$target"
reject cargo --version
chmod 700 "$target"
ln -sfT /bin/false "$wrapper"
reject cargo --version
ln -sfT /usr/bin/env "$wrapper"
mv "$lock" "$lock.orig"
ln -s "$lock.orig" "$lock"
reject cargo --version
mv -T "$lock.orig" "$lock"
mv "$root" "$scratch/redirect"
ln -s "$scratch/redirect" "$root"
reject cargo --version
echo 'Cargo cache guard tests passed.'
