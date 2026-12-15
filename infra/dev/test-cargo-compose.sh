#!/usr/bin/env bash
# Run from the repository root in nix develop .#range, with the runtime image built.
set -euo pipefail
: "${AINIGMA_RUST_COMPOSE:?use nix develop .#range}"
podman image exists localhost/ainigma-dev-runtime || {
  echo "Build the development runtime image first" >&2
  exit 1
}

# Keep publication separate from running stacks. No services or database needed.
project=range-cache-$(openssl rand -hex 6)
scratch=$(mktemp -d)
cleanup() {
  if podman volume exists "${project}_bin"; then podman volume rm "${project}_bin" >/dev/null; fi
  if podman network exists "${project}_default"; then podman network rm "${project}_default" >/dev/null; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
export AINIGMA_DEV_SUPABASE_DIR=$scratch/$project AINIGMA_DEV_PODMAN_SOCKET=$scratch/unused
export AINIGMA_DEV_CREDENTIALS_DIR=$scratch/credentials AINIGMA_DEV_TLS_DIR=$scratch/tls

build=(cargo build --locked --features ainigma-sandbox-worker/dev-podman
  -p ainigma-sandbox-worker -p ainigma-ingress-worker -p ainigma-artifact-builder -p ainigma-range-api)
snapshot() {
  find "${CARGO_TARGET_DIR:?}/debug/deps" -maxdepth 1 -type f ! -name '*.d' \
    -printf '%f %i %T@\n' | LC_ALL=C sort
}

timeout 600 "${build[@]}"
snapshot > "$scratch/native"
timeout 600 bash infra/dev/workers.sh range run --rm --no-deps -T build </dev/null
snapshot > "$scratch/compose"
diff -u "$scratch/native" "$scratch/compose"
timeout 600 "${build[@]}" --message-format=json | jq -ers '
  [.[] | select(.reason == "compiler-artifact")] |
  if length > 0 and all(.[]; .fresh) then "All \(length) Cargo units reused"
  else error("Native Cargo did not reuse all Compose artifacts") end'
