# Fleet manager plan — `ainigma-provision-vm-worker`

Plan for turning the single-VM Step 1 proof into a durable microVM fleet manager.

## Architecture

### Component roles

- **`ainigma` crate — task builder / artifact producer only (no VM provisioning):**
  - Builds tasks based on configuration.
  - Produces the artifacts: binaries, OCI images, custom instructions.
  - Ties the correct flags to the correct learner.
  - May run on a different host VM. It does **not** start, stop, or manage VMs.

- **`ainigma-provision-vm-worker` crate — VM provisioning + fleet management (this crate):**
  - Consumes the built artifact (the digest-pinned OCI image) when the task needs an
    interactive service over the internet (e.g. a shellcode exploit challenge).
  - Provisions and manages microVMs: `start` / `stop` / `restart` / `clean`.
  - Owns the fleet: a registry of running microVMs keyed by `instance_id`, labeled
    by `assignment_id`.
  - Exposes control primitives: `start`, `stop`, `destroy`, `restart`,
    `terminate_assignment(assignment_id)`, `info`, `list`, `list_by_assignment`,
    `note_activity`, `recover`, `shutdown_all`.
  - Owns loopback port allocation (`40000`–`40099`) and the durable local manifest
    (used for recovery and strong-stop tombstones).
  - Owns per-VM inactivity/lifetime cleanup ("clean"). Exposes
    `terminate_assignment(assignment_id)` for assignment-wide teardown; the
    assignment-wide deadline *triggering* is external (assignment config / DB).

### Labels and identity

- `assignment_id` (mandatory): the label that groups VMs so an assignment can be
  torn down as a unit via `terminate_assignment(assignment_id)`. Chosen over
  `task_id` because it is a neutral umbrella for a course assignment *or* a CTF
  challenge, the course is derived from it in the DB, and it does not collide
  with a queue "task".
- `instance_id` (mandatory): the per-learner instance, bound to a learner in the
  database. A microVM cannot exist without both `assignment_id` and `instance_id`.
  The
  fleet manager enforces that both are present and non-empty; the learner binding
  is enforced by the database. `instance_id` is a non-PII identifier; the learner
  linkage lives only in the database.

### Artifact building and consumption

- The `ainigma` crate builds the artifact (binaries, OCI image, custom instructions)
  with the correct flags tied to the correct learner; this may run on a different
  host VM.
- This crate consumes the artifact: it passes the admitted, digest-pinned OCI
  image as a **start argument** — the host-side SmolVM pulls it and boots the VM
  with it; the VM runs the image's own `ENTRYPOINT` + `CMD`. The image is
  **never pulled inside the microVM**.
- Image source is abstracted as `ImageRef` (`Tar` | `RootfsDir` | `Registry`),
  which maps to the string SmolVM's `classify` expects. We **start with `Tar`**;
  switching to an unpacked rootfs directory (`RootfsDir`, used as-is, no
  extraction) is a one-line change.
- Caching shortcut: SmolVM's `AgentClient::prepare_overlay(image, workload_id)`
  gives a shared base image + per-workload overlay (the base is cached and
  reused; only the per-learner delta is new). This replaces the full-size tar
  re-stage once we move off the monolithic tar.

### Strong stop guarantee

`stop` and `destroy` confirm termination before reporting success: they terminate
the complete process subtree (cgroup-aware, not an unverified PID), wait for the
process to die, verify the VM is gone (not running and its loopback port is
closed), and write a tombstone that blocks a delayed or duplicate start. If
termination cannot be confirmed, the operation fails and the resource is not
released.

### Assignment teardown

`terminate_assignment(assignment_id)` is the public API that destroys every VM
labeled with `assignment_id` (e.g. on the assignment-wide deadline). The deadline
*triggering* is external (assignment config / DB); this crate only executes the
teardown.

### Guarantees

- **Ready means reachable:** `start` reports `ready` only after connecting through the loopback forward and confirming the guest service responds.
- **Capacity admission:** a host budget (max VMs, per-VM RAM/CPU/storage, host headroom) bounds `start`; an unconfirmed stop keeps the resource reserved.
- **Liveness:** a dead VM (VMM crashed / process gone) is detected, reported (`Died`/`Failed`), kept reserved, and its absence is confirmed before any reconstruct.
- **Idempotent start:** `start` for an existing `instance_id` reconnects or is blocked — never a second VM.
- **Non-blocking ops:** `start` and `stop`/`destroy` (and therefore
  `restart`, `shutdown_all`, `terminate_assignment`) return immediately
  with the record in `Starting`/`Stopping` (both count toward capacity
  and hold the port); one background thread per op invocation does the
  blocking backend work, and all completions arrive on a single channel
  applied by `poll_completions` (the single point where in-flight
  records resolve; extending to other commands = a new completion
  variant + an apply function). A start stuck past the provisioning
  timeout is `Failed` by the `tick()` backstop; a late completion then
  stops the VM (fail-closed) and releases the port. An unconfirmed stop
  reverts the record to its pre-stop state and emits `StopFailed` (the
  resource stays reserved); a confirmed stop writes the guard only when
  the supervisor records it ("guard written" and "record says stopped"
  are established together).
- **Separate statuses:** execution state (running/stopped) is tracked separately from cleanup state (storage removed).
- **Quarantine:** `recover()` quarantines VMs running but not in the registry; unrelated host resources are left untouched.

## Implementation plan (phased; each step is verified before the next)

### Status (as of this pass)

- **Phase 0 — done.** Mandatory `assignment_id`/`instance_id`, `service: Option<ServiceSpec>`,
  reserved port range `40000`–`40099`, `lifetime` metadata.
- **Image source — done (registry removed).** `ImageRef` is now `Tar | RootfsDir` only. Every
  image (including the Alpine demo) is materialized on the host first: `ImageRef::resolve()`
  stages a tar into SmolVM's content-addressed cache (or canonicalizes an unpacked dir) and
  yields a `local:…` reference + `packed_layers_dir`, mounted via `LaunchFeatures.packed_layers_dir`.
  No registry pull, no `--net` requirement. This replicates the SmolVM CLI `--image` path at
  lib level. `AgentClient::prepare_overlay` (stable) is exposed on the `VmClient` seam as the
  caching shortcut for later; the initial flow is the tar/dir path.
- **Testability without a VM — done.** A `VmBackend`/`VmInstance`/`VmClient` seam; production
  `SmolVmBackend` wraps `AgentManager`; a `#[cfg(test)]` fake drives the full `start`
  orchestration (validate → resolve → attach → start/reconnect → ping → pull → endpoint) without
  KVM.
- **Phase 1.1 — done.** `VmSpec::port_mapping()` → `PortMapping{host,guest}` passed to
  `start_with_full_config`; `ports_match` verified on reconnect; `host_port()` accessor;
  `cleanup()` (stop + `cleanup_data_dir` storage wipe). `host_port` is required when a service
  is declared (auto-allocation arrives with `PortAllocator`, Phase 3.1).
- **Phase 1.2 — done.** Unix-socket shell removed (`ShellServiceSpec`, `ShellEndpoint`,
  `shell_service`, `--socket`/`--shell`/`--tty`). Loopback TCP is the debug path; interactive
  debugging is out-of-band via `smolvm machine exec <name>`.
- **Phase 1.3 — done (verified on a real macOS microVM).**
  - 1.3a (done): `--service GUEST_PORT:HOST_PORT` flag in the demo; `parse_service`
    unit tests.
  - 1.3b (done): neutral demo image — a raw-TCP **echo server** (`demo/`: Dockerfile +
    `build.sh`), the shell's replacement; not a CTF workload.
  - 1.3c (done): integration verified — custom OCI **tar mounts** (packed layers,
    "skipping network pull"), **boots with the image ENTRYPOINT** (root cause was the
    missing `run`; fixed via `run_container_detached`, empty command, keyed by
    `instance_id`, fresh-start only), service **reachable on `127.0.0.1:<host_port>`**,
    **reconnect finds the VM by `instance_id`** (no 2nd VM, no re-run), **auto-kill on
    short lifetime** (stop + port freed). Also added the up-front host-port check.
  - Image path decision: **keep the local tar/dir → virtiofs path** (no guest pull;
    fully isolated). Registry-pull layer dedup is deferred (see TODO — not urgent while
    images are ≤~100 MB).
- **Phase 2 — done (verified without a VM, and on a real macOS microVM).** Strong stop/destroy: `stop()`/
  `destroy()` confirm termination before reporting success — the process subtree
  is gone (SmolVM's identity-verified SIGTERM→SIGKILL kill, then a bounded
  poll of `try_connect_existing`) and the loopback service port is closed
  (connection probe, when a service is declared). A confirmed stop writes a
  **stop guard** (tombstone; atomic write + fsync, per-`instance_id` JSON in
  `<smolvm cache>/ainigma-vm-worker/stop-guards`, outside the VM data dir so
  `destroy`'s wipe cannot remove it) that blocks a delayed or duplicate
  `start` until explicitly cleared. An unconfirmed stop fails, keeps the
  resource reserved (no guard, storage untouched). `start` is fail-closed:
  a guard blocks even when the VM is running (stale guard after an
  out-of-band restart) or when the guard file is unreadable. `destroy()` =
  confirmed stop + storage wipe (wipe only after confirmation). Verified with
  the fake backend, including real loopback-socket port checks. Real-VM
  verification (demo echo image, `--service 31337:40000`): lifetime-expiry
  stop confirmed (process gone, port closed, guard JSON written), a same-id
  start blocked by the guard with the guard's timestamp, an explicit clear
  then a fresh start (no duplicate VM), a detached + reconnect start
  ("reused", no guard while running), and the guard rewritten after the
  final stop.
- **Phase 3 — done (verified without a VM).** `VmSupervisor` fleet manager:
  `PortAllocator` (3.1), the record/state/event model with execution state
  tracked separately from cleanup state (3.2), control operations (3.3):
  idempotent `start` (reconnect, guard-blocked, capacity-admitted; **non-blocking** —
  `Starting` resolves via `poll_start_completions`, the `tick()` backstop fails a start
  stuck past the provisioning timeout and a late completion stops the VM), `stop`/`destroy` (Phase 2 strong
  stop via re-attach; the manager is detached before drop so it can never
  stop a VM it did not start), `restart` (confirmed clean of the old run,
  explicit guard clear, fresh incarnation), `note_activity`,
  `terminate_assignment`, `info`/`list`/`list_by_assignment`, `shutdown_all`;
  `tick()` (3.4: liveness → `Died` kept reserved, lifetime/inactivity →
  confirmed destroy); `recover()` + `shutdown_all()` (3.5: re-adopt /
  quarantine / confirm-gone); capacity admission (3.6: per-VM caps +
  aggregate host budget; unconfirmed stops keep the reservation). A
  re-attached manager that saw a verified PID gains child ownership in
  SmolVM, so every probe/stop path detaches before drop. `VmSpec` now
  accepts a `None` host port (the supervisor allocates it); the CLI path
  (explicit port) is unchanged. **Verified with real VMs**
  (`examples/real_vm_fleet.rs`, run manually): two VMs, out-of-band kill
  → `Died`, `destroy` of the dead VM, `restart` (incarnation 2/3), guard
  block + restart-owned clear, `recover()` re-adopt, `shutdown_all`. The
  real-VM pass exposed a production bug now fixed: a dead VM's boot
  subprocess is a child of the worker and stays a zombie (SmolVM's
  selective reaper is Linux-only), which made the stop's `kill(pid, 0)`
  liveness check report the dead VM as alive — `SmolVmBackend::attach`
  now reaps the VM's exited child before every stop/probe
  (`reap_pid_file`, unit-tested). Orphaned-guard handling: a stop guard
  with no registry record (e.g. after a worker restart) is cleared by
  `start` and the start proceeds as a fresh run — the guard's
  protection window (a delayed start from the previous worker process)
  ended with that process, and the guard is proof the VM was confirmed
  absent; an unreadable guard still blocks (fail-closed), the recorded
  states still refuse a plain start, and the standalone CLI path still
  blocks on any guard.
- **Non-blocking ops — done (verified without a VM; real-VM pass pending
  for this pass).** `start` returns immediately with `Starting` (counts
  toward capacity, holds the port); `stop`/`destroy` return immediately
  with `Stopping` (same capacity/port semantics, pre-stop state + issue
  time recorded for the revert). One background thread per op
  invocation (each `start`/`stop`/`restart` spawns its own thread; no
  pool); all completions arrive on a single channel applied by
  `poll_completions` — the single point where in-flight records
  resolve (extending to other commands = a new completion variant + an
  apply function). The stop thread does only the blocking backend work
  (attach + kill + bounded confirmation, no guard write); the guard is
  written by the supervisor when it records the confirmed stop ("guard
  written" and "record says stopped" established together). An
  unconfirmed stop reverts the record to its pre-stop state and emits
  `StopFailed` (capacity/port kept); a confirmed stop on an already
  resolved record (a late completion after the `tick()` backstop)
  completes the stop (idempotent), while a confirmed stop for a
  replaced record (a newer incarnation in flight) is dropped. `restart`
  is a stop op with a `restart` flag (no `Restarting` state): the
  apply of the confirmed stop clears the guard (the restart owns the
  clear), wipes the storage, and starts the fresh incarnation; a
  failed stop reverts and never starts; a restart from a known-gone
  record (`Stopped`/`Failed`) skips the kill/confirm. `shutdown_all` /
  `terminate_assignment` fan out background stop ops (the records are
  the source of truth for "done"); `tick()` enforces the lifetime /
  inactivity bounds as background destroy ops and backstops stuck
  `Starting`/`Stopping` records (lost threads); `recover()` skips
  in-flight starts/stops. `stop` is refused on `Starting` (the
  provisioning thread owns the VM) and on `Stopped`/`Failed` (nothing
  to stop — use `restart`). The real-VM pass re-verified the full
  10-step scenario with the non-blocking start. Also fixed a
  pre-existing test-infrastructure bug exposed by the extra
  parallelism: the test temp-dir names used
  `SystemTime::now().as_nanos()`, which collides between parallel test
  threads on this host (measured ~34% collision rate), so one test's
  cleanup deleted another test's dir — names now use an atomic counter.
- **Phase 4–6 — not started.**

**Phase 0 — Spec extension (no behavior change)**
- 0.1 Make `assignment_id` and `instance_id` mandatory on the VM spec; add
  `service: Option<ServiceSpec>` (guest TCP service); add the reserved port range
  `40000`–`40099` (100 ports). Keep `lifetime` as metadata.
  - Verify: unit tests for mandatory-id validation; `cargo build` clean; the
    single-VM demo still runs with a placeholder `assignment_id` / `instance_id`.

**Phase 1 — Loopback TCP mapping in `ProvisionedVm`**
- 1.1 When a service is declared, pass `PortMapping { host, guest }` to
  `start_with_full_config`; verify `ports_match` on reconnect; add a `host_port()`
  accessor and a `cleanup()` (wipe storage) method.
  - Verify: unit test that a service spec yields the correct mapping; integration
    test that a guest TCP service is reachable via `127.0.0.1:<host>` and
    unreachable via a non-loopback interface.
- 1.2 Drop the Unix-socket shell: remove `ShellServiceSpec`, the `ShellEndpoint`
  (and its accept/session threads), `shell_service` from `VmSpec`, and the
  `--socket` / `--shell` / `--tty` CLI args. The always-on loopback TCP is the
  local debugging path (`nc 127.0.0.1:<host_port>`), replacing the shell.
  Interactive debugging, when a shell is needed, is done out-of-band with
  `smolvm machine exec <name>` — the worker itself no longer provides one.
  - Verify: `cargo build` clean; `lifecycle.rs` no longer contains the shell
    endpoint; the demo exposes the guest service over the loopback port.
- 1.3 Add a minimal guest service for the demo (the shell's replacement) — a tiny
  `nc`/`socat` echo listener or one-line HTTP server in alpine — so
  `127.0.0.1:<host_port>` has something to reach.
  - Verify: integration — the demo VM's service responds on the loopback port.

**Phase 2 — Strong stop/destroy guarantee (critical)**
- 2.1 Make `stop` / `destroy` confirm termination: terminate the complete process
  subtree, wait for the process to die, verify the VM is gone (not running and
  the loopback port is closed), and write a tombstone that blocks a delayed or
  duplicate start. Return success only after confirmation; unconfirmed → failure
  and the resource stays reserved.
  - Verify: after `stop`, the VM is really gone (no process, port closed); a
    subsequent `start` with the same id is blocked by the tombstone until cleared;
    an unconfirmed termination returns an error and keeps the reservation.

**Phase 3 — Fleet manager (`VmSupervisor`)**
- 3.1 `PortAllocator` (allocate / free / contains over `40000`–`40099`).
  - Verify: unit tests — allocate 100, exhaust → `None`, free, re-allocate, no
    duplicates.
- 3.2 Data model: `VmState`, `StopReason`, `VmEvent`, `VmInfo`, `RecoveryReport`,
  and a `VmRecord` (`assignment_id`, `instance_id`, incarnation, **execution state
  (running/stopped) tracked separately from cleanup state (storage removed)**,
  `created_at`, `last_activity`, ports, image).
  - Verify: compiles; serde round-trip for a record.
- 3.3 Control: `start` (rejects empty ids; **idempotent** create-or-reconnect —
  never a duplicate; allocate port; **provisioning timeout** (e.g. 120s);
  **readiness verification** — connect through the loopback forward and confirm
  the guest service responds before reporting `ready`) / `stop` / `destroy` /
  `restart` / `note_activity` / `terminate_assignment(assignment_id)` (public API —
  destroy all for the assignment) / `info` / `list` / `list_by_assignment`.
  - Verify: unit tests — state transitions, event emission, port allocation,
    `terminate_assignment` targets the right VMs, `start` rejects empty ids, a
    duplicate `start` for a live `instance_id` reconnects (no second VM), and a
    hung `start` fails at the timeout.
- 3.4 Per-VM inactivity/lifetime cleanup + liveness: `tick()` enforces per-VM
  lifetime + inactivity → clean (destroy) + emit events, and observes VM liveness
  — a dead VM (VMM crashed / process gone) is reported (`Died`/`Failed`), kept
  reserved, and its absence is confirmed before any reconstruct. The
  assignment-wide deadline is **not** scheduled here; `terminate_assignment` is
  its public entry point.
  - Verify: unit tests — `tick()` cleans exactly the due VMs (lifetime,
    inactivity), reports a dead VM and keeps it reserved, and emits the right
    events.
- 3.5 `recover()` + `shutdown_all()`. `recover()` quarantines VMs that are
  running but not in the registry and leaves unrelated host resources untouched.
  - Verify: unit test the gone path + report shape + quarantine of an unknown
    VM; integration for the alive path and clean shutdown.
- 3.6 Capacity admission: a host budget (max VMs, per-VM RAM/CPU/storage, host
  headroom) bounds `start`; `start` refuses if the host can't support the next
  VM, and an unconfirmed stop keeps the resource reserved.
  - Verify: unit tests — `start` is refused at the capacity ceiling; an
    unconfirmed stop keeps the reservation; a confirmed stop releases it.

**Phase 4 — Durable manifest + lifetime warning/extension**
- 4.0 Self-contained commands (DB → pgmq): the DB owns identity and policy — it
  allocates `assignment_id`/`instance_id`, resolves `assignment_id → image`
  *before enqueueing*, and enqueues a self-contained message: `assignment_id`,
  `instance_id`, image ref, resources, service, initial lifetime (default 60 min,
  configurable), extend quantum (e.g. 30 min, configurable), warn-ahead
  (e.g. 5 min, configurable). The **max lifetime is worker config, not part
  of the command** (see 4.2). The worker never queries the DB to
  provision; its DB dependency stays: queue in, snapshot out.
- 4.1 Per-VM bounds on the spec: `VmSpec.lifetime` is the initial lifetime
  (already per-VM, set by the DB command). The extension cap is **worker
  config** (`SupervisorConfig.max_lifetime`, e.g. 3 h) — the per-incarnation
  ceiling; there is no per-spec max. The hardcoded `VmSpec` `MAX_LIFETIME`
  (2 h) validation is replaced by `spec.lifetime <= config.max_lifetime`
  checked at `start()`. The
  inactivity bound stays implemented but is **disabled for this deployment**
  (student activity is not monitored yet) — config gotcha: the default 30-min
  inactivity timeout would fire *before* the 60-min lifetime, so the deployed
  config must set inactivity ≥ max lifetime (or make the per-VM inactivity
  bound optional/`None`) until activity monitoring exists.
- 4.2 Lifetime warning + extension (the "dies soon → extend" flow, tied to the
  lifetime since inactivity is unmonitored). **Policy split (confirmed):**
  the DB is authoritative for extensions — it defines the initial lifetime
  cap (e.g. 1 h) and the extension quantum (the amount), decides *when* to
  send `extend`, and carries the duration in the command; the worker is
  authoritative only for the cap. `tick()` uses
  `effective_deadline = max(created_at + lifetime, extended_deadline)`; when
  `now >= effective_deadline − warn_ahead` it emits `VmEvent::LifetimeWarning`
  (once per window; the flag resets when the deadline moves via extension),
  forwarded to the DB → web app ("extend?"). An `extend {instance_id,
  duration}` command computes `new_deadline = effective_deadline + duration`:
  - `new_deadline > created_at + max_lifetime` → **refused** (no clamping —
    the worker must not silently hide a misconfigured command), emits
    `VmEvent::LifetimeExtensionRefused { instance_id,
    reason: MaxLifetimeReached }`; the event signals that **restart is the
    only path forward** — the worker does not auto-restart, the DB decides.
  - otherwise `extended_deadline = new_deadline` and the warning re-arms for
    the new window.
  The **cap window resets per incarnation**: `created_at` is the start of the
  current incarnation; a restart is a fresh run with a fresh DB lifetime
  (fresh flag, per the CTF restart semantics), so the cap bounds one
  incarnation's total — total-time policy stays the DB's (it decides restart
  vs. stop). `extend` is accepted on `Running`/`Died` (reserved states);
  refused otherwise (in-flight or already released). Lifetime expiry →
  confirmed destroy (existing, at the *effective* deadline). `note_activity`
  stays for when activity monitoring arrives; it does not move the lifetime
  deadline.
- 4.3 Durable manifest: a local durable store of the registry (records),
  written on state transitions, loaded at startup; `recover()` then
  re-adopts running VMs *with full fidelity* (last_activity, lifetime/extended
  deadline, assignment labels, incarnation) instead of quarantining everything
  after a worker restart. **`Starting` records are persisted too**: a worker
  restart mid-provisioning orphans the in-flight start (its thread died with
  the process; the boot subprocess may still be running) — `recover()`
  resolves an orphaned `Starting` by attempting a confirmed stop of the
  named VM (it may be running, half-booted, or gone) and marking the
  record `Failed` (port released; a fresh `start`/`restart` re-provisions).
  The manifest is bookkeeping, not existence — the
  host is the source of truth for what is running; `recover()` reconciles.
  Fail-closed fallback: unopenable/corrupt manifest → empty registry +
  `recover()` quarantine + report (never refuse to start). **Storage format
  (decided): JSON file** (`manifest.json` next to the stop guards, path in
  `SupervisorConfig`), behind a small `ManifestStore` trait (`load()` —
  absent → empty, corrupt → `Err`; `save(&[records])` — atomic via
  write-temp + fsync + `rename`) so a later `rusqlite` (SQLite) store is a
  drop-in swap. Single writer (the supervisor thread); dirty-flag + flush
  at the end of `tick()`/`poll_completions()`/`extend()`; a failed flush
  keeps the flag (self-healing retry) and emits a `ManifestSaveFailed`
  event. The stop guards
  stay JSON files in Phase 4 (proven; the standalone CLI path works without
  any DB); moving them into the manifest store (transactional guard + record
  writes) is a small follow-up.
- 4.4 Verification: unit tests vs the fake backend (manifest write/read-back,
  restart re-adopt with fidelity, orphaned-`Starting` resolution,
  corrupt-manifest fallback, warning window
  once-per-window, extension cap); a real-VM pass: start VMs → kill the
  worker process → restart the worker → `recover()` re-adopts → `tick()` →
  `shutdown_all`. **Done:** 100 tests (95 lib + 5 main) pass, clippy clean,
  5/5 repeated full-suite runs with 0 failures; real-VM 11-step scenario
  (2 VMs, demo echo image) PASS — including the worker-restart section
  (the supervisor dies, `recover()` re-adopts both with full fidelity,
  restart/stop/restart/recover/shutdown_all all confirmed, no leftover
  VMs/ports). Note: smolvm v1.16.1 refuses a graceful stop when the guest
  agent does not confirm the filesystem sync (the demo image's agent has
  no safe-shutdown support) — the worker falls back to smolvm's
  identity-verified force kill (`SmolVmInstance::stop`).

**Phase 5 — The worker: main loop with the supervisor**
- 5.1 `main.rs` becomes the worker (the production entry): boot →
  `VmSupervisor` (loads the manifest) → `recover()` → the loop (pgmq-less
  for now: command source is the CLI/subcommands; the loop is
  `poll_completions()` + `tick()` + manifest flush) → graceful shutdown on
  SIGINT/SIGTERM (`shutdown_all()` → bounded drain of `poll_completions()`
  until resolved → manifest flush). The first check in `main` is the
  `_boot-vm` re-exec delegation to `smolvm::internal_boot::run` (the boot
  subprocess is a re-exec of the current binary — without this every VM
  boot breaks). Read-only `list`/`info` subcommands (manifest load +
  probe); the production mutation path is the command source, the CLI is
  read-only.
- 5.2 The current single-VM demo moves to `examples/single_vm_demo.rs`
  (local-only, never shipped — per AGENTS.md).
  - Verify: `cargo build`; worker boots, `recover()`, ticks, shuts down
    gracefully; demo runs from `examples/`.
  - **Done:** 115 tests (111 lib + 4 main) pass, clippy clean, 5/5
    repeated full-suite runs with 0 failures. Worker binary: boots,
    `recover()`, ticks, SIGINT/SIGTERM → graceful shutdown (bounded
    drain) → clean exit; `list`/`info` read-only subcommands verified
    (unknown id → exit 1; the CLI never mutates). Real-VM worker pass
    (2 VMs, demo echo image, two phases): the loop provisions both (the
    `_boot-vm` re-exec delegation is exercised), a simulated crash
    (process exit mid-provisioning → orphaned `Starting`), a worker
    restart → `recover()` re-adopts both with full fidelity →
    `drain_shutdown` (the graceful-shutdown path) → both confirmed
    stopped + guards written; no leftover VMs/ports. The pass also
    surfaced and fixed a real bug: the liveness probe was the guest
    agent's vsock reachability — a VM with a busy agent was marked
    `Died`, and a `provision` command then restarted (killed) a running
    VM. The probe is now the VM's *process* (`VmBackend::process_alive`:
    the pid file's process, after reaping — `enumerate_running` uses it
    too, and no longer creates a manager per VM).
- **Phase 5 review — done** (invalid states, panics, clarity, security;
  re-verified on a real VM):
  - **Error handling is state-based, not string-based.** `handle_command()`
    maps on the record's `VmState` (and the typed `WorkerError` variants
    via `matches!`), never on error-message text. `run_worker()` is
    fault-tolerant (a `wait_for_command` failure warns and retries on the
    next tick; ack/snapshot failures are best-effort) and returns `()`.
  - **Identity is newtyped so arguments cannot be mixed up.**
    `InstanceId`, `AssignmentId`, `HostId`, `CommandId` are transparent
    serde newtypes (with `Display`/`AsRef<str>`/`From<&str>`/`From<String>`)
    carried by `VmSpec`, `VmRecord`, `VmEvent`, `RecoveryReport`,
    `StopGuard`, `WorkerCommand`, `WorkerConfig`, and the supervisor /
    backend / guard seams. A `&str` no longer reaches an identity
    parameter; validation stays at `VmSpec::validate()` / the smolvm name
    checks / the guard-name checks.
  - **`ProvisionedVm` drop never kills.** A dropped handle detaches (the
    VM survives, reparented, and `recover()` re-adopts it); the
    fail-closed late-completion kill is explicit in
    `apply_start_resolution()`. Regression test added (a dropped handle
    detaches, never stops, and the VM survives). A clean worker exit no
    longer kills a running/booting VM whose start completion is still in
    the supervisor's channel.
  - **`start_pending()` flushes the manifest** (fresh `start()` and the
    restart start phase), so a hard crash before the next tick cannot
    lose the `Starting` record and quarantine the surviving VM.
  - **SIGTERM** triggers graceful shutdown (`ctrlc` `termination`
    feature); `drain_shutdown()` counts only `Stopping` records (an
    in-flight `Starting` is left to recovery — the start backstop
    outlives the drain); the final `poll_completions()` after the loop
    closes the shutdown race in the common case.
  - `InMemoryCommandSource` is FIFO; the racy scheduling assertion and a
    flaky shared-host port test were fixed; `process_alive` takes an
    `InstanceId` and treats a malformed/non-positive pid file as unknown
    (`None`), not a wrapped "dead". Real-VM two-phase worker pass:
    PASS (both VMs survive the simulated clean exit; `recover()`
    re-adopts both; `drain_shutdown()` confirms both stops + guards
    written; no leftover VMs/ports).

**Phase 6 — Supabase bridge (done)**

- The production path is hybrid: Tokio/SQLx owns direct PostgreSQL RPCs,
  timers, and a persistent `PgListener`; one dedicated synchronous supervisor
  thread owns every VM and communicates through channels. No database
  connection or transaction is retained while a VM boots or stops.
- The direct worker LOGIN is resolved through `session_user`, not a
  service-role HTTP credential. Startup installs a fresh `process_generation`;
  a replacement on the same host fences and immediately recovers only that
  host's invisible delivery, never another host's live lease.
- `LISTEN`/`NOTIFY` is a wake-up optimization. Startup and bounded fallback
  passes call `claim_next_assignment_work`, so PGMQ visibility and fenced
  domain leases remain durable authority. Completion/failure transactions
  archive messages; workers never acknowledge a message independently.
- The worker fetches the committed artifact only after a provision claim,
  persists local DB binding before launch, uses the instance identity for
  idempotent recovery, verifies readiness once, and commits only a public
  ingress descriptor. Active operation leases renew independently of VM
  health. An unconfirmed cleanup stops renewing and redelivers instead of
  holding a lease forever.
- Expiry is one delayed `cleanup_vm` event. Stop, restart, and membership
  revocation release cleanup immediately. There is no continuous VM-health
  reporting, cron reconciliation, or client-side PGMQ acknowledgement.
- Verification: worker unit suite, strict Clippy, declarative schema sync,
  event-schema pgTAP, delivery/fencing pgTAP against a migrated clone, and a
  real-VM E2E run all pass. The E2E run proves notification → provision →
  readiness descriptor + echo → cleanup event → stopped/archive.

**Phase 7 — Re-evaluation (done)**

- The legacy command-source types remain test/demo seams; production uses the
  database coordinator. README and plan now describe the active path.
- The deleted VM reconciliation suites were intentionally obsolete. The
  event-schema test retains the valuable forced-RLS, direct-table denial,
  public-RPC privilege, secret-projection, and security-definer checks.
- A future small shared durable-Postgres-worker layer is reasonable only after
  the VM and external-access workers have a second truly shared lifecycle
  shape; the current VM coordinator stays explicit rather than prematurely
  abstracting its supervisor/ingress semantics.

## Out of scope for this pass

- OCI image building/publishing and its final artifact service contract. The
  current MVP accepts a digest-checked local `file://` tar below the worker's
  artifact root.

## TODO — image size / dedup (deferred; not urgent while images are small)

The per-VM `overlay.raw` (writable) + the staged image are the big per-VM cost.
Nix-built images share most of their Nix store across variants (only one binary/
flagfile often changes). Optimize **only when images get large** (the shellcode
challenge image is expected to be small, ~≤100 MB, so this is not urgent now):

- [ ] **Base + delta image structure.** Build the image so the Nix store is a
  stable base layer and the per-variant change is a small top layer. SmolVM
  dedupes by whole-tar content hash (and by layer digest on a registry pull), so
  the shared Nix store is staged/stored once and only the small delta is new.
- [ ] **Shared read-only Nix store via virtiofs.** Mount the Nix store read-only
  (the `packed_layers_dir` / `HostMount` path) and keep only the delta in the
  image; one host copy shared by every VM.
- [ ] **Per-instance writable overlay.** Use `persistent_overlay_id` (= `instance_id`)
  so each learner gets its own writable `upper_path` over the shared base, instead
  of a full per-VM image. `prepare_overlay(image, workload_id)` is the lighter
  per-workload variant.
