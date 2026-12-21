# ainigma-sandbox-worker

The Ainigma capability-worker crate for `provision_instance`. Its supervisor,
capacity accounting, port allocation, restart adoption, and database contracts are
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

There is no worker-owned participant shell. The loopback TCP mapping is the sole
ingress destination of a lab.

## Lifecycle guarantees

- **The engine is the only local record.** Every sandbox carries the
  `io.ainigma.sandbox.managed=v1` label (project-specific for the sibling
  containers in `infra/dev`) and its full specification, lab and
  incarnation included, as JSON under `io.ainigma.sandbox.spec`. The worker
  writes no state file of its own. On restart it compares the engine list with
  the ready labs PostgreSQL assigns to this host.
- **Service readiness** requires a running sandbox and a successful
  [declared probe](#service-readiness) through the worker-owned loopback
  forward used by ingress.
- **Idempotent start:** a start for a sandbox that already runs from the same
  specification checks and adopts it, never a second sandbox; one that runs
  from another specification is refused. A sandbox that exists but does not
  run is removed and launched afresh, never booted from its old disk.
- **Confirmed stop:** a stop reports success only after termination is
  confirmed (the process is gone, the loopback port is closed); removal then
  deletes the sandbox with its disk. An unconfirmed stop fails, keeps the
  resource reserved, and leaves storage intact. Removing a sandbox the engine
  does not hold is already done, so every removal is safe to repeat.

## Fleet manager (`SandboxSupervisor`)

`SandboxSupervisor` tracks in memory what this worker process is doing, and
rebuilds the rest from the engine when it starts:

- **Adoption:** at startup it lists the engine once. A running sandbox is
  adopted with its port and capacity; one that does not run is `Died`. A
  labelled sandbox whose specification label is missing or unreadable (one an
  older worker made) is never adopted, only removed by name when its lab's
  cleanup arrives. A worker that cannot list the engine does not start.
- **No resumed operations:** a start or stop a crash interrupted is never
  continued. The database hands that work out again, and the same operations
  redo it from whatever the engine shows.
- **Failed reconnect** leaves a running sandbox `Unready`. New ingress is
  denied. A retry uses the same port, which stays reserved until the worker
  confirms termination.
- **Control:** `start` and `remove` return at once; the engine work runs on a
  background thread and `poll` applies the outcome (`Started`, `StartFailed`,
  `Removed`, `StopFailed`), the single point where a sandbox changes state.
  `remove` works by name, so a cleanup never depends on this process having
  seen the sandbox. `stop_all` stops everything but keeps the disks, for a
  process that lost its fence.
- **Bounded operations:** a start past the provisioning timeout resolves as
  failed (its port stays reserved one more timeout, and a sandbox it boots
  late is removed); a stop past twice its confirmation timeout resolves as
  failed and restores the sandbox's previous state.
- **Liveness:** `observe` lists the engine on a background thread; a running
  sandbox the engine no longer runs or lists becomes `Died`. An observation
  older than a sandbox's start cannot declare it dead.
- **Capacity admission:** a host budget (maximum sandboxes, per-sandbox
  RAM/CPU/storage caps, aggregate host totals) bounds `start`; every tracked
  sandbox counts toward it, a dead one until it is removed.
- **Live status:** `info` and `list` ask the engine at the moment of the call
  and return its record beside what this process is doing with each sandbox
  (`SandboxInfo`). They block for one engine list, so the worker's own loop
  never calls them; the read-only `list`/`info` subcommands, a separate
  process, read the engine's record directly.

## Production database worker

Running `ainigma-sandbox-worker` without a subcommand starts the
event-driven capability worker. It uses a dedicated direct PostgreSQL login;
it does not use the Supabase Data API or a service-role key. PostgreSQL maps
that login's `session_user` to one registered worker host.

The outer Tokio coordinator owns short SQLx RPCs, lease timers, and one
`PgListener`. `LISTEN ainigma_assignment_work` is only a fast wake-up. On
startup and at a bounded interval it also calls the durable
`claim_next_task_work` RPC, so lost/coalesced notifications are safe.
PGMQ visibility, fenced operation leases, and terminal database transactions
remain authoritative.

After engine recovery, only a worker with a bound challenge socket reports
availability for managed runs. Its listener sends an authenticated heartbeat
immediately and every ten seconds. A rejected generation or disabled host
triggers the same shutdown as a lost process fence.

The synchronous `SandboxSupervisor` stays on one dedicated thread and communicates
with the async coordinator through channels; that thread never calls the engine
itself. A provision is committed only after the readiness check succeeds;
cleanup is committed only after termination is confirmed and the sandbox is
removed. A cleanup always removes the sandbox by name, so no crash point can
leave a cleanup that the worker refuses. Completion transactions archive their PGMQ delivery—there is no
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
seconds the worker lists the engine once, and a sandbox the engine no longer
runs or lists (it died, or did not survive a host restart) is reported with
`report_task_instance_lost`. On startup the worker also reports ready labs
absent from a successful engine listing. A same-name sandbox with conflicting
or unreadable identity is rechecked on later passes. A confirmed loss makes
cleanup run at once, freeing the participant's capacity. When the report says no
open lab owns a dead sandbox, the worker removes that incarnation. An unknown liveness answer reports
nothing. The worker stores the public ingress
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
(`30`–`3600`), and `AINIGMA_SANDBOX_WORKER_POLL_SECS` (`1`–`300`). The fixed
host workload profile is set by
`AINIGMA_SANDBOX_CPUS`, `AINIGMA_SANDBOX_MEMORY_MIB`, `AINIGMA_SANDBOX_STORAGE_GIB`, and
`AINIGMA_SANDBOX_OVERLAY_GIB`; it must fit the supervisor's per-sandbox capacity.
`AINIGMA_SANDBOX_MAX_INFLIGHT_PROVISIONS` defaults to the host's sandbox capacity and
cannot exceed it. It is a sandbox-admission concurrency limit, not a database pool
limit.
`AINIGMA_SANDBOX_PORT_RANGE_START` and `AINIGMA_SANDBOX_PORT_RANGE_SIZE` select the
worker-owned loopback range (defaults `40000` and `100`). Infrastructure must
assign disjoint ranges to worker processes sharing a host.

`AINIGMA_SANDBOX_RUNTIME` selects `podman` or `smolvm` process-wide. Every
recorded specification names its runtime, and a worker never adopts a sandbox
of another backend. The VM runtime is compiled only with the `smolvm`
feature, which is off by default: such a build rejects `smolvm` in
configuration and specifications rather than serving the sandbox
with another isolation model, and the `smolvm` examples require
`--features smolvm`. `AINIGMA_SANDBOX_ISOLATION_PROFILE` selects the trusted
`standard` or `setuid-exercise` profile. The latter omits only Podman's
`no-new-privileges` control for tasks whose intended path executes a
setuid binary; participant input and image metadata cannot select the profile.
`AINIGMA_SANDBOX_STATE_DIR` holds the lock that keeps one worker process per
engine, and the SmolVM OCI image views.

Host capacity is independently bounded by `AINIGMA_SANDBOX_MAX_SANDBOXES`, the per-sandbox
ceilings `AINIGMA_SANDBOX_MAX_CPUS`, `AINIGMA_SANDBOX_MAX_MEMORY_MIB`, and
`AINIGMA_SANDBOX_MAX_STORAGE_GIB`, and the aggregate ceilings
`AINIGMA_SANDBOX_TOTAL_CPUS`, `AINIGMA_SANDBOX_TOTAL_MEMORY_MIB`, and
`AINIGMA_SANDBOX_TOTAL_STORAGE_GIB`. For guaranteed capacity, derive these
from resources left after host headroom. An intentionally overcommitted
deployment is best effort and can throttle or OOM under simultaneous peak load;
the built-in library defaults are not a claim about any particular host.

`AINIGMA_SANDBOX_ARTIFACT_ROOT` optionally enables digest-checked
`file:///absolute/path.tar` inputs below that directory for teaching tasks.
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
loopback port can be released or reused; the removal waits until the last relay
of the instance has dropped, and no new relay is pinned meanwhile. A cleanup
that arrives while its sandbox is still starting (a stop or revocation during
provisioning) waits the same way and removes the sandbox once the start
resolves.

Normal SIGINT/SIGTERM leaves running sandboxes for the next worker process,
which adopts them; the database hands it the provisions and cleanups the old
process held on its first claim pass. Losing the database process-generation
fence cancels ingress and gives the supervisor 30 seconds to confirm local
stops while keeping disks. The supervisor waits for each outstanding launch,
including one past its provisioning timeout, before stopping that sandbox.
It cancels pending disk deletions. A deletion already issued to the engine
cannot be recalled. Failed stops, timeouts and an incomplete or still-running
engine inventory prevent confirmation. The supervisor accepts no more work.

`list` and `info <instance-id>` are read-only inspection subcommands that print the
engine's record.

## Runtime-specific preparation and storage

### Podman backend

The Podman backend accepts a local image ID, a digest-pinned registry reference
or a digest-checked OCI archive. Every
container has worker-ownership, instance, isolation-profile, and recorded
specification labels. Reconnect and cleanup inspect those labels and refuse a
foreign or differently configured same-name container.

A participant container runs rootless with a private user namespace,
all capabilities dropped, a read-only root, bounded tmpfs and logs, private
namespaces, cgroup/ulimit bounds, an internal DNS-disabled per-instance network,
and a loopback-only published service. The standard profile enables
no-new-privileges. The explicit setuid-exercise profile omits that one flag but
keeps the remaining containment. A stopped container is replaced, never
restarted; removal deletes only the verified container and its verified
per-instance network. Shared images are never pruned by the worker.

This backend requires native Linux, rootless Podman and cgroup v2. Range and
teaching use `fuse-overlayfs` to translate ownership without rewriting cached
layers. Local Podman assigns each sandbox a distinct block of 65,536 subordinate
UIDs and GIDs with `--userns=auto:size=65536`, excluding the worker account.

The `infra/dev` sibling setup builds with `dev-podman` alone and retains
intermediate IDs 1–65536 on the shared rootless service at
`unix:///run/ainigma-dev/podman.sock`.
The worker shares the host
network for loopback readiness probes. Only the worker gets the Podman socket.
Enabling `smolvm`, including via `--all-features`, keeps Podman local.

The sibling worker receives the Compose project as
`AINIGMA_SANDBOX_DEV_PROJECT`. The default `ainigma-dev` stack retains
the original `dev-v1` label and names. Other projects have distinct container
and network names and a `dev-v1.<project>` ownership label. Use up to 63
lowercase ASCII letters, digits, hyphens or underscores, starting with a
letter or digit. Drain existing custom stacks before switching from the
shared label. Give concurrent workers disjoint loopback port ranges.

### Service readiness

Teaching and range use the same [service declaration](../ainigma-artifact-builder/README.md#instance-services).
The provision claim carries the guest port and normalized readiness settings
from the generation's immutable release. The worker allocates the loopback
port, records the service in the sandbox label and checks it on launch and
reconnect. A changed service prevents reuse. A sandbox without a service
needs no probe. A declared service must have an
allocated port before the worker starts it.

- TCP accepts a connection without sending data.
- HTTP sends one GET, reads at most 8 KiB and 32 headers, and requires the
  configured status. It never follows redirects or collects a response body.
- SSH accepts a server identification beginning with `SSH-2.0-`, with up to
  eight preceding lines and at most 255 bytes per line. It sends no client
  identification or credentials and does no key exchange.

Each attempt has 200 ms, with 50 ms between attempts. The worker stops at
30 seconds or the instance deadline, whichever comes first. The ingress
handshake remains independent. Protocol failure never falls back to TCP.

Apply the core migrations and upgrade all sandbox workers before publishing
tasks with service settings. Retire old worker processes first because
older binaries ignore the new claim field. Existing teaching instances
without settings use TCP on `AINIGMA_SANDBOX_GUEST_PORT`. Existing managed
instances without settings use HTTP 200 on `/ready` at guest port 8080.

### Managed HTTP instances

The builder places each run's private inputs in the final image layer.
Under the provision lease, `private.get_task_instance_input` returns only
`image_ref`, `image_digest` and `deadline_epoch`. For managed work, the deadline
must be live and the reference must equal `sha256:<image_digest>` in the
shared Podman store. The sandbox worker never receives a separate private
input. Teaching tasks have a null deadline.

Use the standard Podman isolation setting and default resource profile.
Keep the host and loopback network private
to trusted services. The worker starts the image as UID and GID 65532 with a
read-only root and logging disabled. It sets an engine timeout and passes the
absolute expiry as `AINIGMA_DEADLINE_EPOCH`.
After a restart the worker refuses traffic to expired or incompatible
containers while retaining them for cleanup. It checks Podman's actual
`ImageID` against the recorded local image before adoption. For every relay,
`private.claim_worker_ingress_session` binds the authorized lab and incarnation
to `managed_image_digest` and `managed_deadline_epoch`. Both values must match
the managed HTTP instance exactly. Only teaching sessions omit both values.

Run `nix develop .#range -c vp run range:supabase:test:workers` for the
managed lifecycle. The test requests a target from the API, waits for the
artifact builder and sandbox worker, checks isolation and image reuse,
then exercises reconnect, loss, replacement and expiry on rootless Podman.

### SmolVM backend

The `smolmachines` SDK runs the `smolvm` engine as a separate program.
Deployments set `SMOLMACHINES_NO_DOWNLOAD=1` and point `SMOLVM` at a compatible
binary. Match the SDK version in `Cargo.lock` or use a newer patch of the
same minor release. The SDK checks that an explicit path exists and leaves
version selection to the deployment.

Without `SMOLVM`, the SDK looks for a compatible engine in the `smol` CLI
or a standalone `smolvm` installation. If downloads are enabled, it can fetch
the matching release and verify its checksum. The worker resolves the engine
before claiming work and prints `SmolVM engine: <path>`. Machines run detached
from the worker, which keeps no VM process or PID file of its own.

The worker owns only machines labelled `io.ainigma.sandbox.managed=v1`; it
never adopts, stops or deletes any other. Each machine also records the
specification it was created from (`io.ainigma.sandbox.spec`), so a running
machine is reused only when its resources, ports and image match.

The backend retains the host-side OCI preparation path. Podman creates a
never-started image holder, and the merged root is exposed through a read-only
bind view that the engine boots without seeing registry credentials. Local
archives and unpacked roots must be absolute paths: the engine treats any other
value as a registry reference. Image-holder mounts are released only after
confirmed VM termination. If preparation was interrupted before the VM was
recorded, cleanup finds this worker's holder by its lab and image labels.
It removes the holder last so an interrupted cleanup can resume.
The SDK's types stay inside the backend.

## Validation and local SmolVM smoke test

The manual real-VM harness runs the worker against a disposable clone of the
local database, with restricted worker and ingress logins and a private SmolVM
engine data directory. It boots a batch of echo-image labs for several
participants, and one participant reaches its lab the way a participant would: through
`ainigma-ingress-worker` with the ticket the database issued, across the
worker's challenge socket to the VM, while a wrong ticket is refused. Both
services run as one account there, so their UID checks pass by equality; the
two-user separation still needs Linux. The harness then ends labs every way a
lab can end: capacity, participant stop, membership revocation, restart, lifetime
expiry, worker crashes before, during and after provisions and cleanups, and a
VM dying underneath the worker. After every step the engine must run exactly
the labs the database calls ready, and at the end nothing may remain. A
contract the system does not keep yet is reported as a `GAP` and fails the run.
Range development and worker registration instructions are in the [generic
local backend runner](../../infra/dev/README.md). Platform tests use the
public four-task fixture and do not depend on private challenge samples or a
model provider. Run the VM harness inside `nix develop .#range -c` with
Supabase running:

    nix develop .#range -c cargo build -p ainigma-sandbox-worker --features smolvm
    nix develop .#range -c cargo build -p ainigma-ingress-worker
    nix develop .#range -c bash -c 'cd crates/ainigma-sandbox-worker && demo/build.sh'
    nix develop .#range -c vp exec node crates/ainigma-sandbox-worker/scripts/e2e_database_worker.mjs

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
The ignored `real_podman_mount_is_read_only_and_recoverable` test prepares a
real Podman mount, checks read-only access and reuse, then runs the worker's
stop operation twice before any VM has been created. It checks that the worker
removes the holder and mount directory and keeps the cached image.

    scratch=$(mktemp -d)
    AINIGMA_SANDBOX_STATE_DIR="$scratch/worker" SMOLVM_DATA_DIR="$scratch/engine" \
      AINIGMA_PODMAN_TEST_IMAGE='registry.example/course/echo@sha256:<digest>' \
      cargo test -p ainigma-sandbox-worker --features smolvm \
      real_podman_mount_is_read_only_and_recoverable -- --ignored

Run it with the same mount privileges and Podman configuration as the worker.
Ordinary tests use a fake Podman host and cover parallel preparation, holder
ownership, restart reuse, cleanup retries, metadata forwarding, and command
timeouts; they do not substitute for the Linux mount/VM smoke checks.
