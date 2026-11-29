# ainigma-sandbox-worker

The Ainigma capability-worker crate for `provision_instance`. Its durable supervisor,
capacity accounting, port allocation, recovery, and database contracts are
runtime-neutral. `SandboxBackend` currently supports:

- hardened rootless Podman containers for the temporary shared-VM teaching
  deployment; and
- SmolVM microVMs through the `smolmachines` SDK, for hosts with native KVM
  or the macOS Hypervisor framework.

Both map the declared TCP service to a worker-owned loopback port in the
reserved range `40000`–`40099`. OCI references are digest-pinned; local
Podman image IDs use the `sha256:<64-hex-id>` form accepted by
`podman run --rm` and are never pulled.

`provision_instance`, `cleanup_instance`, and the `ainigma_instance_worker` database role remain
the established durable database contract. The crate, executable, service,
configuration, and runtime-neutral Rust API use “sandbox worker.”

This is a pre-deployment hard rename, with no legacy executable, environment
variable, or state-path aliases. Drain any sandbox worker test host before
switching its service definition; old and new service identities must not run
against the same worker registration or local state.

There is no worker-owned learner shell. The loopback TCP mapping is the sole
ingress destination selected by the durable instance binding.

## Lifecycle guarantees

- **Ready means reachable:** `start` reports success only after the selected
  runtime is running and a declared service accepts a connection through the
  exact worker-owned loopback forward used by ingress.
- **Idempotent start:** `start` for an existing `instance_id` reconnects —
  never a second sandbox.
- **Strong stop/destroy:** `stop()` and `destroy()` confirm termination
  (the process subtree is gone, the loopback port is closed) before
  reporting success, then write a **stop guard** (tombstone) that blocks a
  delayed or duplicate `start` for the same `instance_id` until it is
  explicitly cleared. An unconfirmed stop fails, keeps the resource reserved,
  and leaves storage intact. `destroy()` additionally wipes the sandbox's storage
  — only after the confirmed stop. The worker reaps a dead sandbox's boot
  subprocess (its child) before every stop/probe, so a crashed sandbox is never
  stuck as a zombie that the stop's liveness check would call "alive".

## Fleet manager (`SandboxSupervisor`)

`SandboxSupervisor` manages named sandboxes under one supervisor. The database
still names the established capability `provision_instance`:

- **Registry + transient handles:** records are the source of truth; sandboxes are
  detached at start (they outlive the handle) and re-attached by name for
  stop/destroy/liveness probes. A re-attached manager is always detached
  before drop so it can never stop a sandbox it did not start.
- **Control:** `start` (idempotent; an orphaned stop guard — no registry
  record, e.g. after a worker restart — is cleared and the start
  proceeds as a fresh run; a recorded non-running sandbox refuses a plain
  start, use `restart`; **non-blocking** — returns `Starting` at once,
  the provisioning thread runs in the background, `poll_completions`
  applies the `Started`/`Failed` transition, and the `tick()` backstop
  fails a start stuck past the provisioning timeout — a late completion
  then stops the sandbox, so a hung boot never leaves an untracked sandbox),
  `stop` / `destroy` (**non-blocking** — return `Stopping` at once; the
  stop thread runs the strong stop — kill + bounded confirmation, no
  guard write; `poll_completions` applies the confirmed stop (guard
  written, port released, `Stopped`/`Destroyed` event); an unconfirmed
  stop reverts the record to its pre-stop state and emits `StopFailed`,
  keeping the resource reserved), `restart` (fully non-blocking: the stop
  phase, then the guard clear the restart owns, the storage wipe, and a
  fresh incarnation — the `Started` event is the ready signal),
  `note_activity`, `terminate_assignment`, `info`, `list`,
  `list_by_assignment`, `shutdown_all` (both fleet ops fan out background
  stop ops; the records are the source of truth for "done").
- **`tick()`:** liveness observation (dead sandbox → `Died`, kept reserved),
  in-flight start backstop (stuck `Starting` → `Failed`), in-flight stop
  backstop (a lost stop thread → revert + `StopFailed`), per-sandbox lifetime
  (effective deadline = max(created + lifetime, extended deadline)) and
  inactivity bounds (background destroy ops), and the once-per-window
  lifetime warning (`LifetimeWarning`, re-armed by an extension).
  The assignment-wide deadline is not scheduled here —
  `terminate_assignment` is its entry point.
- **`extend()`:** the DB-authoritative lifetime extension. The new deadline
  is `effective_deadline + duration`; past the worker's per-incarnation
  `max_lifetime` cap it is refused (`LifetimeExtensionRefused`, restart
  required — the worker never auto-restarts). The cap window resets per
  incarnation (a restart is a fresh run with a fresh lifetime).
- **Durable manifest + crash recovery:** the registry is persisted to a
  JSON manifest (default
  `$AINIGMA_SANDBOX_STATE_DIR/manifest.json`, behind the `ManifestStore` trait — a SQLite store is a
  drop-in swap). A corrupt/missing manifest never bricks the worker: it
  falls back to an empty registry + quarantine. `recover()` then
  resolves the in-flight states a worker death leaves behind: an orphaned
  `Starting` is either re-adopted (the sandbox came up) or failed (the boot
  child is killed, the sandbox confirmed gone); an orphaned `Stopping` uses
  the stop guard as the tiebreaker (guard → stopped; no guard + alive →
  reverted; no guard + dead → guard written now, stopped).
- **`recover()`:** re-adopt running sandboxes in the registry, quarantine running
  sandboxes not in the registry (left untouched), confirm the absence of
  registry sandboxes that are gone, and resolve orphaned in-flight starts
  (re-adopt or kill-boot-child + fail) and stops (guard tiebreaker —
  see above).
- **Capacity admission:** a host budget (maximum sandboxes, per-sandbox
  RAM/CPU/storage caps, aggregate host totals) bounds `start`; running and
  dead-but-uncleaned sandboxes count toward it, an unconfirmed stop keeps its
  reservation.

## Production database worker

Running `ainigma-sandbox-worker` without a subcommand starts the
event-driven capability worker. It uses a dedicated direct PostgreSQL login;
it does not use the Supabase Data API or a service-role key. PostgreSQL maps
that login's `session_user` to one registered worker host.

The outer Tokio coordinator owns short SQLx RPCs, lease timers, and one
`PgListener`. `LISTEN ainigma_assignment_work` is only a fast wake-up. On
startup and at a bounded interval it also calls the durable
`claim_next_assignment_work` RPC, so lost/coalesced notifications are safe.
PGMQ visibility, fenced operation leases, and terminal database transactions
remain authoritative.

The synchronous `SandboxSupervisor` stays on one dedicated thread and communicates
with the async coordinator through channels. It records a local binding as soon
as a provision is claimed, before anything can fail, so a cleanup arriving at
any later point finds the lab. A provision is committed only after the one-time readiness
check succeeds; cleanup is committed only after strong termination is
confirmed. Completion transactions archive their PGMQ delivery—there is no
generic worker-side acknowledgement. Transient provider or local failures
stop lease renewal and redeliver; deterministic artifact/configuration
failures use the fenced terminal-failure RPC. A provision whose lab ended
meanwhile (`instance_provision_superseded`) is dropped, not treated as a lost
lease: the lab's cleanup, which the database always queues, removes its
sandbox.

The database describes event outcomes, not continuous VM health. `ready`
means the worker verified readiness during provisioning. A delayed durable
`cleanup_instance` event enforces expiry, while explicit stop/revocation events make
the cleanup immediately visible. The one health event is loss: every 15
seconds the worker probes its ready labs, and a sandbox the backend confirms
is not running (it died, or did not survive a host restart) is reported with
`report_assignment_instance_lost`. Its cleanup then runs at once, freeing the
learner's capacity. An unknown probe answer reports nothing. The worker stores the public ingress
descriptor in the database, never its private loopback forward.

After opening the backend and every ten seconds while connected, the worker
renews the session's database authorization. With less than five minutes left,
a valid renewal adds 15 minutes to the lab expiry, capped by the original
authorization time plus the configured absolute lifetime and by the submission
deadline. Cleanup and expiry cannot be reversed by a renewal. The relay's
renewable lease enforces lab expiry independently of its fixed connection limit.

### Required configuration

- `AINIGMA_SANDBOX_WORKER_DATABASE_URL`: direct/session-pooled PostgreSQL URL for
  the host's restricted LOGIN role. Do not put it through transaction pooling:
  `LISTEN` needs a persistent session.
- `AINIGMA_SANDBOX_INGRESS_HOST`: public ingress DNS name or routable address.
  Loopback, unspecified addresses, and `localhost` are rejected.

Useful optional settings are `AINIGMA_SANDBOX_INGRESS_PORT` (default `31337`),
`AINIGMA_SANDBOX_GUEST_PORT` (default `31337`), `AINIGMA_SANDBOX_LEASE_SECONDS`
(`30`–`3600`), `AINIGMA_SANDBOX_WORKER_POLL_SECS` (`1`–`300`), and
`AINIGMA_SANDBOX_WORKER_BINDINGS_PATH`. The fixed host workload profile is set by
`AINIGMA_SANDBOX_CPUS`, `AINIGMA_SANDBOX_MEMORY_MIB`, `AINIGMA_SANDBOX_STORAGE_GIB`, and
`AINIGMA_SANDBOX_OVERLAY_GIB`; it must fit the supervisor's per-sandbox capacity.
`AINIGMA_SANDBOX_MAX_INFLIGHT_PROVISIONS` defaults to the host's sandbox capacity and
cannot exceed it. It is a sandbox-admission concurrency limit, not a database pool
limit.
`AINIGMA_SANDBOX_PORT_RANGE_START` and `AINIGMA_SANDBOX_PORT_RANGE_SIZE` select the
worker-owned loopback range (defaults `40000` and `100`). Infrastructure must
assign disjoint ranges to worker processes sharing a host.

`AINIGMA_SANDBOX_RUNTIME` selects `podman` or `smolvm` process-wide. Every
manifested specification records the runtime, and startup refuses a manifest
from another backend. The VM runtime is compiled only with the `smolvm`
feature, which is off by default: such a build rejects `smolvm` in
configuration, manifests, and specifications rather than serving the sandbox
with another isolation model, and the `smolvm` examples require
`--features smolvm`. `AINIGMA_SANDBOX_ISOLATION_PROFILE` selects the trusted
`standard` or `setuid-exercise` profile. The latter omits only Podman's
`no-new-privileges` control for assignments whose intended path executes a
setuid binary; learner input and image metadata cannot select the profile.
`AINIGMA_SANDBOX_STATE_DIR` owns the manifest and stop guards.

Host capacity is independently bounded by `AINIGMA_SANDBOX_MAX_SANDBOXES`, the per-sandbox
ceilings `AINIGMA_SANDBOX_MAX_CPUS`, `AINIGMA_SANDBOX_MAX_MEMORY_MIB`, and
`AINIGMA_SANDBOX_MAX_STORAGE_GIB`, and the aggregate ceilings
`AINIGMA_SANDBOX_TOTAL_CPUS`, `AINIGMA_SANDBOX_TOTAL_MEMORY_MIB`, and
`AINIGMA_SANDBOX_TOTAL_STORAGE_GIB`. For guaranteed capacity, derive these
from resources left after host headroom. An intentionally overcommitted
deployment is best effort and can throttle or OOM under simultaneous peak load;
the built-in library defaults are not a claim about any particular host.

`AINIGMA_SANDBOX_ARTIFACT_ROOT` is optional: setting it enables the legacy,
digest-checked `file:///absolute/path.tar` channel below that directory.
OCI and local Podman image-ID inputs do not need it. Local image IDs require
the builder and sandbox to use the same Podman store.

Challenge relay serving is disabled unless `AINIGMA_SANDBOX_CHALLENGE_SOCKET` names
a bounded absolute Unix socket path. When enabled,
`AINIGMA_SANDBOX_EXPECTED_INGRESS_UID` is required and must identify the colocated
ingress service user; the database registration must contain the same trusted
peer UID. The socket parent must be owned by the sandbox worker with exact mode
`0700` or shared-group mode `0750`; the socket is created as `0660`. The
ingress and sandbox worker use the dedicated shared group only for filesystem
traversal and still authenticate reciprocal process UIDs with Unix peer
credentials. On macOS, direct developer processes share one account UID, so
the distinct-UID contract must be verified on Linux.
`AINIGMA_SANDBOX_MAX_INGRESS_SESSIONS` bounds concurrent claimed sessions (default
`1024`). Challenge claim, renewal, and closure RPCs use a separate bounded
SQLx pool so ordinary provisioning cannot starve their 30-second authorization
leases. Cleanup first cancels and drains pinned relay sessions before the sandbox's
loopback port can be released or reused; a stop deferred behind that drain
resumes once the last relay of the instance has dropped (a resume that cannot
proceed is retried on a bounded interval), with the ordinary stop event or
durable redelivery owning the rest, and a local sandbox that is already gone
reports its terminal event without issuing a stop. A cleanup that arrives while
its sandbox is still starting (a stop or revocation during provisioning) waits
the same way and stops the sandbox once the start resolves.

Normal SIGINT/SIGTERM preserves detached sandboxes and bindings for a replacement
worker to recover. Losing the database process-generation fence stops local
sandboxes before exit. `list` and `info <instance-id>` remain read-only inspection
subcommands.

## Runtime-specific preparation and storage

### Podman backend

The Podman backend validates a digest-pinned registry reference or imports one
digest-checked OCI archive and starts the immutable local image identity. Every
container has worker-ownership, instance, isolation-profile, and effective-spec
fingerprint labels. Reconnect and cleanup inspect those labels and refuse a
foreign or differently configured same-name container.

A learner container runs rootless with a unique automatic subordinate-ID range,
all capabilities dropped, a read-only root, bounded tmpfs and logs, private
namespaces, cgroup/ulimit bounds, an internal DNS-disabled per-instance network,
and a loopback-only published service. The standard profile enables
no-new-privileges. The explicit setuid-exercise profile omits that one flag but
keeps the remaining containment. Stopped containers retain their writable state
for restart; destroy removes only the verified container and its verified
per-instance network. Shared images are never pruned by the worker.

This backend requires native Linux, rootless Podman, cgroup v2, and enough
subordinate UID/GID ranges for 65,536 IDs per simultaneous container. It does
not work as a direct macOS worker through a remote Podman machine because the
worker-owned Unix socket and loopback publications belong to the Linux host.

### SmolVM backend

The backend drives machines through the `smolmachines` SDK, which runs the
`smolvm` engine as a separate program: `SMOLVM` names it, or the SDK uses an
installed engine of its own minor version, or it fetches that release and
checks it against the release's checksum list. `SMOLMACHINES_NO_DOWNLOAD=1`
forbids the fetch; deployments set it with `SMOLVM`. The worker resolves the
engine at startup and prints it as `SmolVM engine: <path>`, so a missing or
incompatible engine stops it before it claims work. Machines run detached from
the worker, which keeps no VM process or PID file of its own.

The worker owns only machines labelled `io.ainigma.sandbox.managed=v1`; it
never adopts, stops or deletes any other. Each machine also carries the
digest of the specification it was created from (`io.ainigma.sandbox.spec`),
so a running machine is reused only when its resources, ports and image match.

The backend retains the host-side OCI preparation path. Podman creates a
never-started image holder, and the merged root is exposed through a read-only
bind view that the engine boots without seeing registry credentials. Local
archives and unpacked roots must be absolute paths: the engine treats any other
value as a registry reference. Image-holder mounts are released only after
confirmed VM termination. The SDK's types stay inside the backend and never
leak into the shared supervisor contract.

## Validation and local SmolVM smoke test

The manual real-VM harness runs the worker against a disposable clone of the
local database, with a restricted worker login and a private SmolVM engine data
directory. It boots a batch of echo-image labs for several learners and then
ends them every way a lab can end: capacity, learner stop, membership
revocation, restart, lifetime expiry, worker crashes before, during and after
provisions and cleanups, and a VM dying underneath the worker. After every
step the engine must run exactly the labs the database calls ready, and at the
end nothing may remain. A contract the system does not keep yet is reported as
a `GAP` and fails the run. Run it inside `nix develop` with Supabase running:

    cargo build -p ainigma-sandbox-worker --features smolvm
    (cd crates/ainigma-sandbox-worker && demo/build.sh)
    vp exec node crates/ainigma-sandbox-worker/scripts/e2e_database_worker.mjs

For a database-free local VM check, build the raw-TCP echo image and run the
example rather than the production worker binary:

    cd crates/ainigma-sandbox-worker/demo && ./build.sh
    cargo run -p ainigma-sandbox-worker --features smolvm --example single_smolvm_demo -- \
      --image crates/ainigma-sandbox-worker/demo-image.tar \
      --service 31337:40000

Then `nc 127.0.0.1 40000` should echo bytes. The loopback port is debugging
only; the shellcoding ingress uses the committed public descriptor and its
separate worker-to-ingress connection protocol.

On a Linux worker, the same example accepts
`--image registry.example/course/echo@sha256:<digest>` instead of a tar path.
The ignored `real_podman_mount_is_read_only_and_recoverable` test exercises real
Podman preparation, read-only enforcement, reuse, and cleanup without a VMM:

    AINIGMA_PODMAN_TEST_IMAGE=registry.example/course/echo@sha256:<digest> \
      cargo test -p ainigma-sandbox-worker \
      real_podman_mount_is_read_only_and_recoverable -- --ignored

Run it with the same mount privileges and Podman configuration as the worker.
Ordinary tests use a fake Podman host and cover parallel preparation, holder
ownership, restart reuse, cleanup retries, metadata forwarding, and command
timeouts; they do not substitute for the Linux mount/VM smoke checks.
