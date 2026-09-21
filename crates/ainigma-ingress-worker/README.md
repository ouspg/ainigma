# ainigma-ingress-worker

Bounded plaintext challenge ingress for Ainigma. PostgreSQL authorizes and
reserves every connection; the ingress opens only the registered local Unix
socket and forwards bytes after the sandbox worker independently claims the session
and replies `READY`.

The public listener accepts either `AINIGMA/1 <ticket>` or authenticated HTTP
CONNECT as specified in [PLAN.md](PLAN.md). Tickets, authentication headers,
and workload payloads are never logged. Raw TCP remains plaintext in this
iteration, so deployment must keep the existing Nginx and host controls in
front of the listener.

## Configuration

Required environment variables:

- `AINIGMA_INGRESS_DATABASE_URL`: direct or session-pooled PostgreSQL URL for
  a dedicated LOGIN role granted `ainigma_ingress`.
- `AINIGMA_INGRESS_PUBLIC_AUTHORITY`: the exact `host:port` accepted by HTTP
  CONNECT.

`AINIGMA_INGRESS_LISTEN` defaults to `127.0.0.1:31337`. A fresh process UUID is
generated unless `AINIGMA_INGRESS_PROCESS_GENERATION` is supplied. Deployment
may also tune the bounded handshake, admission, backend-open, session, and
database-pool limits documented by the `AINIGMA_INGRESS_*` names in
`src/config.rs`; invalid or out-of-range values fail startup.

The database identity and registered ingress host must agree, and the
registered endpoint's expected worker UID must match the Unix peer credential.
The worker performs the reciprocal ingress-UID check. Do not point the service
at an unprotected or shared socket directory.

## Relay selection

The production path is the fixed-buffer Tokio relay. The Linux-only
`splice-prototype` feature is deliberately disconnected from the service path;
see [SPLICE_EVALUATION.md](SPLICE_EVALUATION.md) for the target-host benchmark
gate, reproducible local comparison, and current decision.

## Checks

```sh
env RUSTC_WRAPPER= cargo test -p ainigma-ingress-worker
env RUSTC_WRAPPER= cargo clippy -p ainigma-ingress-worker --all-targets -- -D warnings

# Linux only: conformance plus direct/buffered/splice benchmark JSON
crates/ainigma-ingress-worker/scripts/compare-relays-linux.sh
```
