# Local Compose topology

This sample keeps the same important service boundary as the deployed NixOS
hosts while leaving development Supabase under the Supabase CLI:

```text
browser :8080 ─┐
               ├─ Nginx container ─ host.docker.internal:4323 ─ vp run dev
browser :8000 ─┘       └─ Supabase CLI gateway on its CLI-owned network

TCP :31337 ─ Nginx stream proxy ─ Linux VM ingress :31338 ─ sandbox worker ─ Podman
```

The final TCP path routes through Nginx to Linux ingress on port `31338`.
When the native ingress service is absent, connections fail closed instead of
being handled by a development substitute.

## Start and stop

Using Vite+ tasks:

```sh
vp run local:up           # Start Supabase and Nginx
vp run dev                # Run Astro natively on port 4323
vp run local:status       # Show status of Compose and Supabase CLI
vp run local:logs         # Follow Compose logs
vp run local:down         # Remove only Ainigma Compose services
```

Or directly via the wrapper script:

```sh
./infra/local/compose.sh up
./infra/local/compose.sh logs
./infra/local/compose.sh down
```

The Supabase CLI exclusively owns its generated Docker network. The wrapper
starts Supabase normally, verifies that ownership, and joins only the Ainigma
containers to that external network. It never creates, reconfigures, or removes
the Supabase network and never mutates Supabase containers.
`local:down` removes only the Ainigma Compose containers. Nginx reaches the
host-native Astro development server through
`host.docker.internal`; keep `vp run dev` running separately.

Local endpoints:

- web through Nginx: `http://127.0.0.1:8080`
- Supabase through Nginx: `http://127.0.0.1:8000`
- challenge TCP through Nginx: `127.0.0.1:31337`
- Supabase Studio remains at the CLI endpoint: `http://127.0.0.1:54323`

The local edge intentionally omits ACME, TLS, HSTS, and staging Basic Auth.
Those are public-host concerns and would either fail or give misleading results
on localhost. Nginx still exercises the HTTP/WebSocket proxy, security headers,
request/connection limits, and TCP stream path from the NixOS front host.

## Workers

Nix builds layered Nginx and external-access worker images for the active Docker
target (`linux/amd64` or `linux/arm64`); Compose only runs the loaded images. A
Linux host uses its persistent Nix store, while macOS uses the persistent store
in the OrbStack worker machine. A hash of the complete image specification and
contents is recorded as a label, so `local:up` skips unchanged images. Nginx's
typed module remains the single owner of shared proxy, security, limit, and
stream policy. Local Compose
uses native `vp run dev` for fast web refresh. Secrets are decrypted in memory
using SOPS and passed via environment variables—no plaintext files are stored
on disk.

```sh
# Uses default encrypted staging secrets file via sops exec-env:
./infra/local/compose.sh up --external-worker

# Or specify an alternate SOPS secrets file:
./infra/local/compose.sh up --external-worker --secrets infra/nix/secrets/workers/staging/data/ainigma_external_access_worker_staging.yaml
```

If GitHub credentials (`GITHUB_TOKEN` or `GITHUB_APP_*`) are already present in the
calling shell's environment, `compose.sh` passes them directly to the container.

Its database URL deliberately uses the local PostgreSQL superuser, matching the
existing local-development instructions. Deployed workers must continue using
their dedicated least-privilege login roles.

Run both `ainigma-sandbox-worker` and `ainigma-ingress-worker` directly on a
Linux host or VM, not in Compose. On NixOS, import the flake's
`nixosModules.challenge-worker-podman-local` module for the pinned runtime,
separate UIDs, protected shared Unix socket, two-container resource profile, and the
correct local port split. A privileged nested Podman container or a mounted host
engine socket would collapse the intended isolation boundary. Supply dedicated
worker-login URLs in its SOPS files; never reuse the local Postgres superuser
for these services.

The first Linux pilot may use a digest-checked local tar or a digest-pinned OCI
reference. On non-NixOS Linux, reproduce the rootless subordinate-ID mapping,
systemd ownership, and sandboxing from
`infra/nix/modules/challenge-workers.nix`; simply running both binaries as your
login account does not test the reciprocal UID contract.

Native ingress binds `0.0.0.0:31338` because Nginx owns the public local port
`31337`. Docker Desktop on macOS also requires the non-loopback bind for its
`host.docker.internal` gateway. Configure the sandbox worker's published ingress as
`challenge.local.test:31337`, not its private loopback container port.

## macOS worker machine

OrbStack can run the complete NixOS worker configuration, including both Rust
services and rootless Podman. It is a good functional-development target, but
it is not production isolation: OrbStack machines share its Linux kernel, and
Apple Silicon cannot provide nested KVM for the SmolVM backend.

First provision dedicated local `ingress` and `instance_worker` logins and their host
registrations through the `infra/pulumi/worker-logins` ownership path. That
project currently accepts deployment stacks only, so a reviewed persistent
local stack remains an explicit prerequisite; this wrapper never mutates the
database or falls back to the Postgres superuser. Use the local Supabase
endpoint (`127.0.0.1:54322`, TLS disabled) while provisioning, then expose the
two resulting URLs to the VM through the OrbStack database gateway:

```sh
export AINIGMA_LOCAL_INGRESS_DATABASE_URL='postgresql://...@docker.orb.internal:54322/postgres?sslmode=disable'
export AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL='postgresql://...@docker.orb.internal:54322/postgres?sslmode=disable'
vp run local:worker:up
```

The wrapper creates an architecture-native machine from the image pinned in
`flake.nix`, disables OrbStack's global LAN port exposure, copies its generated
OrbStack base module, and switches that machine to the repository's local worker
module. Credentials go only to service-owned, mode-0400 runtime files in the VM;
they are neither copied into the Nix store nor written into the repository. Run
it under `sops exec-env` or a
password-manager environment command to avoid persistent shell exports.
OrbStack requires a one-time restart after changing the LAN exposure setting;
the wrapper stops before deployment and tells you when that is necessary.

`vp run local:worker:up` also starts the local Supabase/Nginx topology. Keep
`vp run dev` running separately for Astro. Nginx reaches OrbStack ingress at
macOS port `31338`; the VM reaches Supabase through
`docker.orb.internal:54322`. Later package or configuration changes are applied
with `vp run local:worker:deploy`; systemd restarts both services,
so updated credentials and worker binaries take effect without rebuilding the
machine.

Use `vp run local:worker:status`, `vp run local:worker:logs`, and
`vp run local:worker:stop` for the VM. Stopping it intentionally leaves the
Supabase and Nginx development services alone.
