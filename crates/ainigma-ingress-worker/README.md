# ainigma-ingress-worker

Bounded plaintext ingress for Ainigma. PostgreSQL authorizes and
reserves every connection. Ingress opens only the registered local Unix
socket and forwards bytes after the sandbox worker independently claims the session
and replies `READY`.

The public listener accepts either `AINIGMA/1 <ticket>` or authenticated HTTP
CONNECT as specified in the [handshake implementation](src/handshake.rs). Tickets, authentication headers,
and workload payloads are never logged. Raw TCP remains plaintext in this
iteration, so deployment must keep the existing Nginx and host controls in
front of the listener.

## Managed HTTP connections

The local range keeps the listener private on `127.0.0.1:31338`. Its [HTTPS reverse proxy](../ainigma-range-api/README.md#target-access) sends `AINIGMA/1 MANAGED <instance-uuid> <ticket>\r\n`. Ingress submits the ticket digest and expected instance to PostgreSQL. Admission checks ownership, live authorization, instance generation and per-task budgets before selecting the registered worker. Only after the worker claims the session can ingress reply `OK <milliseconds>\n` and relay bytes.

For local range database, builder and worker setup, see the [generic backend runner](../../infra/dev/README.md). Platform tests exercise the public four-task TOML fixture; they do not depend on private challenge samples or a model provider.

A managed connection lasts at most five seconds and ends earlier when the ticket expires. The same ticket can authorize another connection within its configured lifetime. Teaching tickets and managed tickets use separate admission functions. The teaching protocol and session duration are unchanged.

Ingress binds the TCP listener before registering its process generation. It
reports availability to PostgreSQL immediately and every ten seconds through
the control pool. A rejected generation or disabled host stops ingress.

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
compare the two relays with the Linux script under Checks.

## Checks

```sh
nix develop .#range -c cargo test --locked -p ainigma-ingress-worker
nix develop .#range -c cargo clippy --locked -p ainigma-ingress-worker --all-targets -- -D warnings

# Linux only: conformance plus direct/buffered/splice benchmark JSON
nix develop .#range -c bash crates/ainigma-ingress-worker/scripts/compare-relays-linux.sh
```
