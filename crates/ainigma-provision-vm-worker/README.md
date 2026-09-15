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
  — only after the confirmed stop.

## Fleet manager (`VmSupervisor`)

`VmSupervisor` manages many named microVMs under one supervisor (the
`provision_vm` capability worker core):

- **Registry + transient handles:** records are the source of truth; VMs are
  detached at start (they outlive the handle) and re-attached by name for
  stop/destroy/liveness probes. A re-attached manager is always detached
  before drop so it can never stop a VM it did not start.
- **Control:** `start` (idempotent, bounded by a provisioning timeout — a
  hung boot/pull fails and never leaves an untracked VM), `stop`,
  `destroy`, `restart` (confirmed clean of the old run, explicit guard
  clear, fresh incarnation), `note_activity`, `terminate_assignment`,
  `info`, `list`, `list_by_assignment`, `shutdown_all`.
- **`tick()`:** liveness observation (dead VM → `Died`, kept reserved),
  per-VM lifetime and inactivity bounds (confirmed destroy). The
  assignment-wide deadline is not scheduled here — `terminate_assignment`
  is its entry point.
- **`recover()`:** re-adopt running VMs in the registry, quarantine running
  VMs not in the registry (left untouched), confirm the absence of registry
  VMs that are gone.
- **Capacity admission:** a host budget (max VMs, per-VM RAM/CPU/storage
  caps, aggregate host totals) bounds `start`; running and dead-but-
  uncleaned VMs count toward it, an unconfirmed stop keeps its
  reservation.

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
