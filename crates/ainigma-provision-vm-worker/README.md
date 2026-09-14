# ainigma-provision-vm-worker

Step 1 proof for the Ainigma capability worker.

The crate starts a named SmolVM through AgentManager, pulls an OCI image
through AgentClient, and exposes a worker-owned Unix socket. Each connection
is bridged to a fresh Alpine container running /bin/sh through SmolVM's
channel-driven interactive API.

This uses the agent/OCI layer rather than the low-level VmConfig API. An OCI
image reference such as alpine:3.22 is not a VM root filesystem; it must be
pulled into the agent's storage disk and launched with RunConfig.

## Local smoke test

The default demo needs guest networking for the initial image pull:

    SMOLVM_LIB_DIR=/path/to/vendor/smolvm/lib \
      cargo run -p ainigma-provision-vm-worker -- \
      --name ainigma-shell-demo \
      --net

The worker prints the managed socket path. In another terminal, connect to
that printed path:

    printf 'echo hello from alpine\nexit\n' | nc -U /path/printed/by/the/worker

The socket is always placed below the worker-managed temporary directory in a
per-VM directory. A custom `--socket` path is accepted only when it is inside
that directory; the worker creates the directories with mode `0700` and the
socket with mode `0600`. The prototype allows one active shell connection per
VM; additional connections receive `AINIGMA_BUSY` until it is released.

The VM name is stable. Starting the command again with the same resource
settings reconnects to the existing VM instead of creating a second one.

On macOS, a freshly built binary needs the vendored Hypervisor entitlement
before booting:

    codesign --force --sign - \
      --entitlements vendor/smolvm/smolvm.entitlements \
      target/debug/ainigma-provision-vm-worker
