# ainigma-provision-vm-worker

The Ainigma capability-worker crate for `provision_vm`: it starts a named
SmolVM through `AgentManager`, prepares a digest-pinned OCI image with **host
Podman**, runs the image's own `ENTRYPOINT` + `CMD`, and maps a
declared guest TCP service to a worker-owned loopback port in the reserved
range `40000`–`40099`.
Local `docker save` tar and unpacked-rootfs sources remain available as explicit
alternatives. The guest never pulls from a registry or receives its credentials.

There is no worker-owned shell: the loopback TCP mapping is the local
debugging path, and interactive debugging is done out-of-band
(`smolvm machine exec <name>`).

## Lifecycle guarantees

- **Ready means reachable:** `start` reports success only after the agent
  responds and the image is staged; a declared service is verified through the
  loopback forward.
- **Idempotent start:** `start` for an existing `instance_id` reconnects —
  never a second VM.
- **Strong stop/destroy:** `stop()` and `destroy()` confirm termination
  (the process subtree is gone, the loopback port is closed) before
  reporting success, then write a **stop guard** (tombstone) that blocks a
  delayed or duplicate `start` for the same `instance_id` until it is
  explicitly cleared. An unconfirmed stop fails, keeps the resource reserved,
  and leaves storage intact. `destroy()` additionally wipes the VM's storage
  — only after the confirmed stop. The worker reaps a dead VM's boot
  subprocess (its child) before every stop/probe, so a crashed VM is never
  stuck as a zombie that the stop's liveness check would call "alive".

## Fleet manager (`VmSupervisor`)

`VmSupervisor` manages many named microVMs under one supervisor (the
`provision_vm` capability worker core):

- **Registry + transient handles:** records are the source of truth; VMs are
  detached at start (they outlive the handle) and re-attached by name for
  stop/destroy/liveness probes. A re-attached manager is always detached
  before drop so it can never stop a VM it did not start.
- **Control:** `start` (idempotent; an orphaned stop guard — no registry
  record, e.g. after a worker restart — is cleared and the start
  proceeds as a fresh run; a recorded non-running VM refuses a plain
  start, use `restart`; **non-blocking** — returns `Starting` at once,
  the provisioning thread runs in the background, `poll_completions`
  applies the `Started`/`Failed` transition, and the `tick()` backstop
  fails a start stuck past the provisioning timeout — a late completion
  then stops the VM, so a hung boot never leaves an untracked VM),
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
- **`tick()`:** liveness observation (dead VM → `Died`, kept reserved),
  in-flight start backstop (stuck `Starting` → `Failed`), in-flight stop
  backstop (a lost stop thread → revert + `StopFailed`), per-VM lifetime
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
  JSON manifest (default `~/Library/Caches/smolvm/ainigma-vm-worker/
  manifest.json`, behind the `ManifestStore` trait — a SQLite store is a
  drop-in swap). A corrupt/missing manifest never bricks the worker: it
  falls back to an empty registry + quarantine. `recover()` then
  resolves the in-flight states a worker death leaves behind: an orphaned
  `Starting` is either re-adopted (the VM came up) or failed (the boot
  child is killed, the VM confirmed gone); an orphaned `Stopping` uses
  the stop guard as the tiebreaker (guard → stopped; no guard + alive →
  reverted; no guard + dead → guard written now, stopped).
- **`recover()`:** re-adopt running VMs in the registry, quarantine running
  VMs not in the registry (left untouched), confirm the absence of
  registry VMs that are gone, and resolve orphaned in-flight starts
  (re-adopt or kill-boot-child + fail) and stops (guard tiebreaker —
  see above).
- **Capacity admission:** a host budget (max VMs, per-VM RAM/CPU/storage
  caps, aggregate host totals) bounds `start`; running and dead-but-
  uncleaned VMs count toward it, an unconfirmed stop keeps its
  reservation.

## Production database worker

Running `ainigma-provision-vm-worker` without a subcommand starts the
event-driven capability worker. It uses a dedicated direct PostgreSQL login;
it does not use the Supabase Data API or a service-role key. PostgreSQL maps
that login's `session_user` to one registered worker host.

The outer Tokio coordinator owns short SQLx RPCs, lease timers, and one
`PgListener`. `LISTEN ainigma_assignment_work` is only a fast wake-up. On
startup and at a bounded interval it also calls the durable
`claim_next_assignment_work` RPC, so lost/coalesced notifications are safe.
PGMQ visibility, fenced operation leases, and terminal database transactions
remain authoritative.

The synchronous `VmSupervisor` stays on one dedicated thread and communicates
with the async coordinator through channels. It records a local binding before
launching a VM. A provision is committed only after the one-time readiness
check succeeds; cleanup is committed only after strong termination is
confirmed. Completion transactions archive their PGMQ delivery—there is no
generic worker-side acknowledgement. Transient provider or local failures
stop lease renewal and redeliver; deterministic artifact/configuration
failures use the fenced terminal-failure RPC.

The database describes event outcomes, not continuous VM health. `ready`
means the worker verified readiness during provisioning. A delayed durable
`cleanup_vm` event enforces expiry, while explicit stop/revocation events make
the cleanup immediately visible. The worker stores the public ingress
descriptor in the database, never its private loopback forward.

### Required configuration

- `AINIGMA_VM_WORKER_DATABASE_URL`: direct/session-pooled PostgreSQL URL for
  the host's restricted LOGIN role. Do not put it through transaction pooling:
  `LISTEN` needs a persistent session.
- `AINIGMA_VM_INGRESS_HOST`: public ingress DNS name or routable address.
  Loopback, unspecified addresses, and `localhost` are rejected.

Useful optional settings are `AINIGMA_VM_INGRESS_PORT` (default `31337`),
`AINIGMA_VM_GUEST_PORT` (default `31337`), `AINIGMA_VM_LEASE_SECONDS`
(`30`–`3600`), `AINIGMA_VM_WORKER_POLL_SECS` (`1`–`300`), and
`AINIGMA_VM_WORKER_BINDINGS_PATH`. The fixed host workload profile is set by
`AINIGMA_VM_CPUS`, `AINIGMA_VM_MEMORY_MIB`, `AINIGMA_VM_STORAGE_GIB`, and
`AINIGMA_VM_OVERLAY_GIB`; it must fit the supervisor's per-VM capacity.
`AINIGMA_VM_MAX_INFLIGHT_PROVISIONS` defaults to the host's VM capacity and
cannot exceed it. It is a VM-admission concurrency limit, not a database pool
limit.
`AINIGMA_VM_PORT_RANGE_START` and `AINIGMA_VM_PORT_RANGE_SIZE` select the
worker-owned loopback range (defaults `40000` and `100`). Infrastructure must
assign disjoint ranges to worker processes sharing a host.

Host capacity is independently bounded by `AINIGMA_VM_MAX_VMS`, the per-VM
ceilings `AINIGMA_VM_MAX_CPUS`, `AINIGMA_VM_MAX_MEMORY_MIB`, and
`AINIGMA_VM_MAX_STORAGE_GIB`, and the aggregate ceilings
`AINIGMA_VM_TOTAL_CPUS`, `AINIGMA_VM_TOTAL_MEMORY_MIB`, and
`AINIGMA_VM_TOTAL_STORAGE_GIB`. Deployment configuration must derive these
from capacity left after host headroom; the built-in library defaults are not a
claim about any particular host.

`AINIGMA_VM_ARTIFACT_ROOT` is optional: setting it enables the legacy,
digest-checked `file:///absolute/path.tar` channel below that directory.
OCI inputs do not need it.

Challenge relay serving is disabled unless `AINIGMA_VM_CHALLENGE_SOCKET` names
a bounded absolute Unix socket path. When enabled,
`AINIGMA_VM_EXPECTED_INGRESS_UID` is required and must identify the colocated
ingress service user; the database registration must contain the same trusted
peer UID. The socket parent must be owned by the VM worker with exact mode
`0700` or shared-group mode `0750`; the socket is created as `0660`. The
ingress and VM worker use the dedicated shared group only for filesystem
traversal and still authenticate reciprocal process UIDs with Unix peer
credentials. On macOS, direct developer processes share one account UID, so
the distinct-UID contract must be verified on Linux.
`AINIGMA_VM_MAX_INGRESS_SESSIONS` bounds concurrent claimed sessions (default
`1024`). Challenge claim, renewal, and closure RPCs use a separate bounded
SQLx pool so ordinary provisioning cannot starve their 30-second authorization
leases. Cleanup first cancels and drains pinned relay sessions before the VM's
loopback port can be released or reused.

Normal SIGINT/SIGTERM preserves detached VMs and bindings for a replacement
worker to recover. Losing the database process-generation fence stops local
VMs before exit. `list` and `info <instance-id>` remain read-only inspection
subcommands.

## OCI preparation and storage

Commit `artifact_ref = registry.example/course/task` and
`artifact_digest = <64-character SHA-256 manifest or image-index digest>`.
An embedded `@sha256:…` must agree with that digest. Tags are replaced by the
committed digest before Podman is invoked. Podman selects the native platform;
this path does not emulate foreign architectures.

Each admitted VM's existing provisioning thread performs the following:

1. Check for the pinned image in local Podman; pull only if missing. Per-image
   locks coalesce preparation; unrelated images can prepare concurrently.
   Podman owns manifest handling, whiteouts, decompression and shared layers.
2. Create a named, labelled, **never-started** container as a durable image
   holder, then obtain its merged filesystem with `podman mount`.
3. Expose a host-enforced read-only bind view through SmolVM's
   `packed_layers_dir`. No tar export, full-rootfs copy or custom layer unpacker
   is involved. The single-layer wrapper also handles scratch/Nix-only roots.
4. Forward image command, environment, working directory and user to SmolVM;
   the guest writes into its own persistent overlay. Return readiness through
   the normal supervisor completion channel.

The supervisor and async database coordinator do not perform these Podman
calls. Host capacity bounds admitted VMs, including those still preparing.
Commands have deadlines (30 seconds normally, 5 minutes for pulls and lock
waits); the default supervisor provisioning backstop is 15 minutes to include
a cold pull and contention. Operation leases continue renewing independently.

The Podman channel requires a **native Linux host**, local Podman in `PATH`,
and mount privileges (normally a rootful worker). Configure registry access
using Podman's auth file / `REGISTRY_AUTH_FILE`; it is never mounted into the
guest. Remote Podman, including a macOS Podman machine, cannot supply a local
rootfs to this worker and is rejected. Tar/rootfs sources still work on macOS.

Holder names and locks live under SmolVM's cache at `.ainigma-oci`. They survive
worker restarts and remain pinned while detached VMs run. Keep the worker/VMM
in a persistent host mount namespace; do not give replacement worker processes
isolated, disposable mount namespaces. Cleanup first confirms VM death, then
unmounts the views and removes only that holder. Busy mounts fail cleanup and
remain retryable. Shared images are retained; disk-budget/cache eviction is
still an operator responsibility. Do not prune containers owned by live VMs.

## Validation and local VM smoke test

The manual real-VM harness builds a disposable database clone and restricted
worker login, boots the echo image, verifies its loopback service, sends a
durable cleanup event, and removes its test resources:

    cargo build -p ainigma-provision-vm-worker
    codesign --force --sign - \
      --entitlements vendor/smolvm/smolvm.entitlements \
      target/debug/ainigma-provision-vm-worker
    vp exec node crates/ainigma-provision-vm-worker/scripts/e2e_database_worker.mjs

For a database-free local VM check, build the raw-TCP echo image and run the
example rather than the production worker binary:

    cd crates/ainigma-provision-vm-worker/demo && ./build.sh
    cargo run -p ainigma-provision-vm-worker --example single_vm_demo -- \
      --image crates/ainigma-provision-vm-worker/demo-image.tar \
      --service 31337:40000

Then `nc 127.0.0.1 40000` should echo bytes. The loopback port is debugging
only; the shellcoding ingress uses the committed public descriptor and its
separate worker-to-ingress connection protocol.

On a Linux worker, the same example accepts
`--image registry.example/course/echo@sha256:<digest>` instead of a tar path.
The ignored `real_podman_mount_is_read_only_and_recoverable` test exercises real
Podman preparation, read-only enforcement, reuse, and cleanup without a VMM:

    AINIGMA_PODMAN_TEST_IMAGE=registry.example/course/echo@sha256:<digest> \
      cargo test -p ainigma-provision-vm-worker \
      real_podman_mount_is_read_only_and_recoverable -- --ignored

Run it with the same mount privileges and Podman configuration as the worker.
Ordinary tests use a fake Podman host and cover parallel preparation, holder
ownership, restart reuse, cleanup retries, metadata forwarding, and command
timeouts; they do not substitute for the Linux mount/VM smoke checks.
