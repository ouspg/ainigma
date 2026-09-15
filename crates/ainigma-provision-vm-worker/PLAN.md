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
- **Bounded start:** `start` is bounded by a provisioning timeout (e.g. 120s); a hung boot/pull is a failure.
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
  idempotent `start` (reconnect, guard-blocked, capacity-admitted, bounded by
  a provisioning timeout — a hung boot/pull fails and the background
  handle's drop stops any VM it booted), `stop`/`destroy` (Phase 2 strong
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
  (explicit port) is unchanged. A real-VM pass for `tick()`/`recover()`
  is the recommended verification before Phase 4.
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

**Phase 4 — Durable manifest (recovery + strong-stop tombstones)**
- 4.1 Local manifest: atomic write + fsync **before** external creation; epoch
  timestamps; a tombstone per stopped/destroyed VM.
  - Verify: unit tests — write/read-back, atomicity, fsync, and that a tombstone
    blocks a delayed start.

**Phase 5 — Wire up + keep demo**
- 5.1 Export from `lib.rs`; keep the `main.rs` demo working.
  - Verify: `cargo build`; demo runs.

**Phase 6 — Re-evaluation (per AGENTS.md)**
- 6.1 Review maintainability, dead code, reuse, idempotency, and performance;
  confirm no duplicate logic and that the dropped shell left no dead code.

## Out of scope for this pass (next phase)

- The database-mirroring control loop (poll control commands, write events to
  Supabase) and the Supabase schema/RPCs — separate, after the fleet manager is
  verified.
- OCI image building orchestration (the `ainigma` crate building/publishing the
  artifact, possibly on a different host VM).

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
