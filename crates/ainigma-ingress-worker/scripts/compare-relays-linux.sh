#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Linux ]]; then
  echo "compare-relays-linux.sh requires Linux (use the documented Docker command)" >&2
  exit 2
fi

iterations="${ITERATIONS:-5}"
binary="${CARGO_TARGET_DIR:-target}/release/examples/relay_compare"

env RUSTC_WRAPPER= cargo test \
  -p ainigma-ingress-worker \
  --features splice-prototype \
  --test relay_backends_linux
env RUSTC_WRAPPER= cargo build \
  -p ainigma-ingress-worker \
  --release \
  --features splice-prototype \
  --example relay_compare

for workload in bulk interactive idle churn; do
  for backend in direct buffered splice; do
    case "$workload" in
      bulk)
        "$binary" --backend "$backend" --workload bulk \
          --iterations "$iterations" --concurrency 4 --bytes 67108864
        ;;
      interactive)
        "$binary" --backend "$backend" --workload interactive \
          --iterations "$iterations" --concurrency 4 --exchanges 10000
        ;;
      idle)
        "$binary" --backend "$backend" --workload idle \
          --iterations "$iterations" --concurrency 100 --idle-millis 1000
        ;;
      churn)
        "$binary" --backend "$backend" --workload churn \
          --iterations "$iterations" --concurrency 64 --sessions 1000
        ;;
    esac
  done
done
