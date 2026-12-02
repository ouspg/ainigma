Still intentionally deferred: publishing the OCI artifact/service contract, separate ingress implementation, cache eviction, and any shared “durable Postgres worker” abstraction.

The worker now delegates OCI transport and layer storage to host Podman. See
[README.md](README.md#oci-preparation-and-storage) for the implemented contract.

Use a private OCI registry, not a database blob or one full tar per generated artifact.

Digest-pinned registry inputs remain the multi-host channel. For the colocated
Podman MVP, the artifact builder commits a local `sha256:<image-id>` and the
sandbox resolves it from the same store without pulling; `file://…tar` remains
the explicit cross-store fallback. A changed tar defeats layer reuse because
the legacy cache treats the whole tar as one input.

The target contract should be:

```text
DB: registry.example/ainigma/task-image  +  sha256:<immutable manifest digest>
    (or sha256:<local image ID> when builder and sandbox share one store)
supervisor: admits and persists the VM intent, then spawns its start thread
start thread: Podman pull/cache → owned mount → SmolVM start → ready result
```

Do not persist a signed download URL in Postgres. Persist the durable repository reference plus manifest digest; give the worker a narrowly scoped registry pull credential locally, or mint a short-lived pull token only when it claims work.

OCI is designed for this: a manifest references content-addressed blobs/layers, so unchanged base layers download once and are reused; pulls can verify blob digests and resume with HTTP ranges. [OCI Distribution Specification](https://github.com/opencontainers/distribution-spec/blob/main/spec.md)

Recommended flow:

1. Artifact builder pushes immutable OCI layers and the final manifest to the private registry.
2. It commits the repository reference and manifest digest through the existing artifact-completion transaction, which then enqueues `provision_instance`.
3. The worker claims the operation and the supervisor durably records `Starting`.
4. Its per-VM start thread asks Podman for the pinned image; same-image locks
   serialize preparation and cached layers are reused.
5. It mounts the merged rootfs read-only and starts SmolVM, then reports the
   result to the single-owner supervisor. No custom OCI cache task is needed.

Layer policy matters:

- Cache secret-free base/toolchain layers globally on each worker.
- Put the per-participant flag/run-specific content in one final private layer.
- Cache that final layer only under a private per-resource policy; never mount or reuse it for another participant.
- Pin referenced cache entries while VMs use them; evict unreferenced layers under a disk budget.

Downloads run outside the supervisor command handler, with bounded subprocess
deadlines and independent async lease renewal. The supervisor remains the
single owner of durable admission and lifecycle state. Cancellation of an
already-running start uses the existing backstop and late-completion cleanup;
there is no immediate per-download cancellation API yet.

Supabase remains the source of authorization, durable metadata, and events. It is acceptable for small generic artifacts, but using Storage for full OCI image files would make us reimplement registry manifests, layer deduplication, resumable pulls, and cache semantics.

## OCI registry

I’ll check how registry credentials reach the worker’s Podman commands and where they should be stored.

Already supported: the worker’s Podman subprocesses inherit `REGISTRY_AUTH_FILE`.

Create credentials once, using a registry account/token with **pull-only access**:

```sh
podman login --authfile /var/lib/ainigma/registry-auth.json \
  registry.example
```

Then configure the worker service with:

```ini
REGISTRY_AUTH_FILE=/var/lib/ainigma/registry-auth.json
```

- Keep the file readable only by the worker account. Stored credentials are base64-encoded, **not encrypted**.
- On NixOS, provision it through your secret manager—not plaintext in the Nix store.
- Credentials stay on the host; neither the database job nor the guest needs them.
- Keep TLS verification enabled. Podman handles registry authentication during pulls. [Authentication documentation](https://docs.podman.io/en/latest/markdown/podman-login.1.html)

Buildah supports the same auth-file approach, so authentication does not materially favor either tool.
