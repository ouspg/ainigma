# Linux `splice` evaluation

Production selection remains **buffered Tokio**. The `splice-prototype`
feature is excluded from default builds and is not connected to the service
path.

## Reproduce locally

On Linux, from the repository root:

```sh
crates/ainigma-ingress-worker/scripts/compare-relays-linux.sh
```

The script first runs the same binary-integrity, early-payload, half-close,
backpressure, exact-cap, and cancellation cases against both relay backends.
It then builds one release benchmark executable and prints one JSON row for
each direct, buffered, and `splice` run under bulk, interactive, idle, and
connection-churn loads. `ITERATIONS` defaults to five.

On macOS, the same comparison can run in Linux without mixing target artifacts:

```sh
docker run --rm \
  --mount type=bind,src="$PWD",dst=/workspace \
  --mount type=volume,src=ainigma-cargo-registry,dst=/usr/local/cargo/registry \
  --mount type=volume,src=ainigma-cargo-git,dst=/usr/local/cargo/git \
  --mount type=volume,src=ainigma-ingress-target,dst=/target \
  -w /workspace rust:1.98-slim-bookworm bash -c \
  'CARGO_TARGET_DIR=/target RUSTC_WRAPPER= crates/ainigma-ingress-worker/scripts/compare-relays-linux.sh'
```

## Local result

The post-ownership-cleanup run on Linux kernel
`7.0.14-orbstack-00380-ga7e0a2dc9535` used five iterations per process. Bulk
transferred 1.25 GiB through four concurrent sessions, interactive performed
200,000 32-byte request/response exchanges, idle held 100 sessions for one
second in each iteration, and churn opened 5,000 sessions with concurrency 64.

| Workload                | Buffered Tokio | Tokio + `splice` | `splice` difference |
| ----------------------- | -------------: | ---------------: | ------------------: |
| Bulk throughput         |  4525.12 MiB/s |    4238.84 MiB/s |              -6.33% |
| Bulk process CPU        |      930.46 ms |        832.16 ms |             -10.57% |
| Bulk peak RSS           |       4824 KiB |         4520 KiB |              -6.30% |
| Interactive p99         |          63 us |            59 us |              -6.35% |
| Interactive process CPU |     1568.69 ms |       2001.81 ms |             +27.61% |
| Idle process CPU        |       90.56 ms |        110.54 ms |             +22.07% |
| Idle peak RSS           |      10020 KiB |        10708 KiB |              +6.87% |
| Churn wall time         |      113.76 ms |        189.32 ms |             +66.42% |
| Churn process CPU       |      415.29 ms |        733.31 ms |             +76.57% |

Every run finished with an FD delta of zero. This environment does not expose
the target NixOS service sandbox, full Nginx/ingress/worker chain, real VMs,
database work, or reliable kernel socket/pipe memory attribution, so these
numbers are evidence against enabling `splice`, not the final target-host
capacity result.

The local result misses both 20% improvement alternatives. Its modest bulk CPU
saving is coupled to lower throughput, substantially more CPU for interactive,
idle, and churn work, and an idle-memory regression above 5%. Buffered Tokio
therefore remains the only production path. Retain the isolated prototype only
until the same script and full-path acceptance load are run on the target NixOS
host; if that target run also misses the gate, remove the feature, test, example,
and `rustix` dependency together.
