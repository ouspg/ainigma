# ainigma-provision-vm-worker

The Ainigma capability-worker crate for `provision_vm`: it starts a named
SmolVM through `AgentManager`, stages a **local** OCI image (a `docker save`
tar or an unpacked rootfs directory — registry pull is disabled, so no guest
networking is needed), runs the image's own `ENTRYPOINT` + `CMD`, and maps a
declared guest TCP service to a worker-owned loopback port in the reserved
range `40000`–`40099`.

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

## The worker (production entry, Phase 5)

`ainigma-provision-vm-worker` (no subcommand) is the capability worker:
boot → `VmSupervisor` (loads the durable manifest) → `recover()` (re-
adopts running VMs, resolves the in-flight states a previous worker
death left behind) → the main loop → graceful shutdown on SIGINT/
SIGTERM (`shutdown_all()` → bounded drain → manifest flush).

The loop is `poll_completions()` → bounded command wait → `tick()` →
best-effort event send. The command source and the state sink are
traits (`CommandSource` / `StateSink`); Phase 5 ships `NoCommandSource`
(control loop only — the CLI is read-only: `list`, `info <id>`) and
`NoopStateSink`. Phase 6 drops in a pgmq `CommandSource` (a sync
Postgres client long-poll in — **no ack-on-accept**: the command stays
in-flight in the queue until the DB side archives it on the terminal
commit) and a pgmq **event** `StateSink` (events out, with the ingress
meta + the command message id) — the loop shape does not change.
Commands are self-contained (`WorkerCommand`: `provision` / `stop` /
`restart` / `extend` / `terminate`); the worker never queries the DB to
provision, and a DB outage never gates the control loop.

The liveness probe is the VM's *process* (the pid file's process,
after reaping a dead child) — not the guest agent's vsock
reachability. A VM with a busy agent is still alive; a vsock probe
would mark it `Died`, and a `provision` command would then restart
(kill) a running VM.

**Identity is newtyped.** `InstanceId`, `AssignmentId`, `HostId`, and
`CommandId` are transparent serde newtypes (with `Display`,
`AsRef<str>`, `From<&str>`, `From<String>`) carried by `VmSpec`,
`VmRecord`, `VmEvent`, `RecoveryReport`, `StopGuard`, `WorkerCommand`,
and `WorkerConfig`. An identity parameter no longer accepts a bare
`&str`, so `instance_id` / `assignment_id` (and the like) cannot be
mixed up; validation stays at `VmSpec::validate()` / the smolvm name
checks / the guard-name checks. Error handling is state-based
(`handle_command()` maps on `VmState` and the typed `WorkerError`
variants, never on error-message text).

**A dropped `ProvisionedVm` handle never kills the VM.** It detaches
(the VM survives, reparented, and `recover()` re-adopts it); the
fail-closed late-completion kill is explicit in the supervisor's
`apply_start_resolution()`. A clean worker exit therefore never kills a
running/booting VM whose start completion is still in the supervisor's
channel. `start_pending()` flushes the manifest (fresh `start()` and
the restart start phase) so a hard crash before the next tick cannot
lose the `Starting` record and quarantine the surviving VM.

## Local smoke test

The demo image is a raw-TCP echo server (see `demo/`):

    cd demo && ./build.sh          # -> demo-image.tar (requires Docker)

Start it (needs a real VM / `/dev/kvm`):

    cargo run -p ainigma-provision-vm-worker -- \
        --image demo/demo-image.tar \
        --service 31337:40000

Verify the mapping on loopback:

    nc 127.0.0.1 40000
    hello
    # -> hello   (echoed back)

The mapping must be reachable on loopback and unreachable via a non-loopback
host interface.

The VM name is stable. Starting the command again with the same resource
settings reconnects to the existing VM instead of creating a second one —
unless a stop guard exists for the name (after a confirmed stop), in which
case the start is blocked until the guard is cleared. `--detach` leaves the
VM running and exits.

On macOS, a freshly built binary needs the vendored Hypervisor entitlement
before booting:

    codesign --force --sign - \
      --entitlements vendor/smolvm/smolvm.entitlements \
      target/debug/ainigma-provision-vm-worker
