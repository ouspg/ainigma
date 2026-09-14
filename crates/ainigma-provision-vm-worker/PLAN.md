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
- This crate consumes the artifact: it pulls the admitted, digest-pinned OCI image
  into the microVM and runs the image's own `ENTRYPOINT` + `CMD`. It never builds
  or personalizes the artifact.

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
  confirm no duplicate logic and that the shell socket stays diagnostic-only.

## Out of scope for this pass (next phase)

- The database-mirroring control loop (poll control commands, write events to
  Supabase) and the Supabase schema/RPCs — separate, after the fleet manager is
  verified.
- OCI image building orchestration (the `ainigma` crate building/publishing the
  artifact, possibly on a different host VM).
