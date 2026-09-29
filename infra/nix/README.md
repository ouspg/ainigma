# NixOS image

Run the flake commands below from the repository root.

Build the private CSC cPouta QCOW2 image on an x86_64 Linux builder:

```sh
nix build .#packages.x86_64-linux.openstack-image
```

The image uses cloud-init, creates `cloud-user` from OpenStack metadata, regenerates SSH host keys, and supports ACPI shutdown and volume hotplug. It contains no secrets.

See requirements in here: https://docs.csc.fi/cloud/pouta/adding-images/

## Rust worker builds

The Rust workspace is built with [crane]: one dependency derivation per system, keyed by
the workspace manifests, `Cargo.lock` and the nixpkgs toolchain. Source edits do not
rebuild dependencies. Final worker derivations share those artifacts but filter sources
to their own package, local path dependencies, and the target roots Cargo needs to
recognize other workspace members. Workspace-wide checks retain the full Cargo source
set, including examples, integration tests and fixtures.

```sh
nix build .#packages.x86_64-linux.ingress-worker
nix build .#packages.x86_64-linux.sandbox-worker
nix build .#packages.x86_64-linux.external-access-worker
nix build .#checks.x86_64-linux.clippy
nix build .#checks.x86_64-linux.fmt
nix build .#checks.x86_64-linux.rust-toolchain
```

`nix develop` (or direnv, which activates the shell automatically) provides the same
Rust toolchain as the builds plus Node 24; `vp` resolves to the version pinned in
`package-lock.json`. Cargo's target directory stays outside the repository.
`rust-toolchain.toml` mirrors the Nix toolchain for rustup users, and the
`rust-toolchain` check fails when the two drift apart.

Rust builds follow the `nixpkgs-unstable` input, while deployment and runtime packages
stay on the pinned stable channel. `nix flake update nixpkgs-unstable` moves the
toolchain; update `rust-toolchain.toml` in the same change so the check keeps passing.

`smolvm` is a git dependency whose submodules use SSH remotes that cannot be fetched
here. The flake fetches the submodule-free checkout pinned by `pins.smolvm.cargoHash`,
which must be updated together with `pins.smolvm.version`.

The sandbox worker is built without its `smolvm` feature, so the deployed worker runs
the `podman` runtime. Re-enabling the VM backend requires a separately named package
that enables `--features smolvm` and deliberately supplies its VM runtime.

[crane]: https://crane.dev

## Deployment inventory: Pulumi → NixOS

Provision the base image, hosts and network with Pulumi first. The OpenStack
program writes the deployment inventory directly from its typed resource outputs:

```sh
pulumi -C infra/pulumi up --stack staging
git diff -- infra/nix/deployments/
```

Use the intended stack name explicitly:

| Pulumi stack | Generated inventory                     |
| ------------ | --------------------------------------- |
| `staging`    | `infra/nix/deployments/staging.json`    |
| `production` | `infra/nix/deployments/production.json` |

Keep one active owning stack per environment. Unknown names fail before image
preparation or cloud resource declarations. A production inventory is generated
only after configuring and updating the production stack; do not seed it with
staging addresses. This change does not initialize that stack.

The `deployment-inventory` command resource waits for the hosts, floating IP
and data-volume attachment, validates the three IPv4 addresses, and atomically
writes only its environment's JSON file. It consumes typed Pulumi values, not parsed
CLI output. No credentials are included. Preview never writes the file; each
update checks it and repairs a missing file without rewriting unchanged content.
Expect one inventory command update even when cloud resources are unchanged.
Destroy leaves this source file intact. It is written on the machine running
Pulumi; remote CI must return it as an artifact for review and commit.

Only deploy NixOS after the **whole Pulumi update succeeds**. A failed update
may leave the previous inventory or one reflecting a partial update; the file is
not a cross-resource transaction or a success marker. Review/refresh Pulumi state
before updating if cloud resources may have changed outside Pulumi.

Review and commit the generated file with the deployment configuration. It is
intentionally **not ignored**: Git flakes and the hosts' Git-based automatic
upgrades must receive the same inventory. When first adding this change, include
the new `deployment.nix` reader and JSON file in Git before using `--flake .`.
Nix reads the JSON as an ordinary source input; no live commands, environment
variables, import-from-derivation, or `--impure` are required. Missing/invalid
inventory fails evaluation instead of falling back to an old address.

Only the front configuration requires this inventory. The base OpenStack image
can be built before addresses exist, avoiding a provisioning/build dependency
cycle. Unqualified NixOS host targets (`ainigma-front`, `ainigma-data`, and
`ainigma-worker`) now select production; `ainigma-staging-*` targets select
staging. Both use the matching deployment inventory, public settings, and
environment-specific secret paths. The normal production data and front
configurations require `supabase.production.env`; the one-time
`ainigma-data-bootstrap` target is for initial host setup before that file
exists. NixOS continues to own service ports.

After reviewing the inventory, deploy the host configuration separately:

```sh
nix run nixpkgs#nixos-rebuild -- switch \
  --flake .#ainigma-front \
  --build-host ainigma-prod-front \
  --target-host ainigma-prod-front \
  --elevate=sudo
```

The SSH aliases below are still operator configuration; inventory generation does not
modify SSH configuration or host-key trust. Use the inventory's `frontPublicIpv4`,
`dataPrivateIpv4` and `workerPrivateIpv4` when setting up those aliases.

## Building initial image

If the current machine is not `x86_64`, the initial image remotely for CSC deployment.
For example:

```sh
nix build \
  --store ssh-ng://nixos \
  .#packages.x86_64-linux.openstack-image \
  --no-link \
  --print-out-paths

# Modify the image path based on previous output
nix copy \
  --no-check-sigs \
  --from ssh-ng://nixos \
  /nix/store/...-nixos-disk-image

# Symlink to output dir with .qcow2 file
ln -s /nix/store/...-nixos-disk-image ./infra/nix/result
ll result/
total 4730112
-r--r--r--  1 root  nixbld   2.2G Jan  1  1970 ainigma-nixos-csc-pouta.qcow2
dr-xr-xr-x  3 root  nixbld    96B Jan  1  1970 nix-support/

```

## Configuring `ainigma-data`

The `ainigma-data` NixOS configuration enables Podman, uses the Supabase
self-hosted release selected in `flake.nix`, hardens SSH, enables weekly garbage
collection and host updates, and opens TCP ports `22`, `443`, `5432`, and `8000`
in the host firewall. Worker database traffic uses Supavisor session mode on
`5432`; transaction port `6543` is intentionally not exposed because durable
workers use session features such as `LISTEN/NOTIFY`.

Pulumi must attach the protected Cinder data volume first and reports its ID and device. A small fail-closed NixOS service accepts only a Cinder-style `/dev/vdb`: it formats a blank disk or relabels the initial ext4 label `vdb` to `ainigma-data`, but refuses every other existing filesystem or label. NixOS then mounts only `LABEL=ainigma-data` at `/var/lib/ainigma`, so later remounts do not depend on the Linux device name. Supabase refuses to initialize or start unless that path is a mount point.

Configure production SSH aliases for the public front host and private data host
using Pulumi's `frontServerOutput` and `dataServer` outputs. Reach the data host
through the front host with an SSH jump:

```sshconfig
Host ainigma-prod-front
  HostName <FRONT_FLOATING_IP>
  User cloud-user
  IdentityFile ~/.ssh/id_ainigma_prod

Host ainigma-prod-data
  HostName <DATA_FIXED_IPV4>
  User cloud-user
  IdentityFile ~/.ssh/id_ainigma_prod
  ProxyJump ainigma-prod-front
```

For a new production data host, first deploy the bootstrap configuration. It
mounts the Cinder volume and installs `ainigma-supabase-init`, but does not
configure SOPS for the not-yet-created environment or start Supabase and its
worker:

```sh
nix run nixpkgs#nixos-rebuild -- switch \
  --flake path:.#ainigma-data-bootstrap \
  --build-host ainigma-prod-data \
  --target-host ainigma-prod-data \
  --elevate=sudo
ssh ainigma-prod-data sudo ainigma-supabase-init
```

The initializer creates the persistent Supabase environment on the mounted
volume. Before importing, replace the generated `CERTBOT_EMAIL` placeholder
with the real ACME contact address; the init command generates the
`SUPABASE_PUBLISHABLE_KEY` along with the auth keys. Then import that
environment into the operator's SOPS-protected
production file (the recovery key stays local), add the resulting inputs to
Git, and deploy the regular production target:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
./infra/nix/scripts/import-supabase-env.sh production
sops -d infra/nix/supabase.production.env >/dev/null
git add infra/.sops.production.yaml infra/nix/supabase.production.env \
  infra/nix/secrets/workers/production/data/ainigma_external_access_worker_production.yaml
```

The data host builds and activates its regular configuration only after that
step:

```sh
nix run nixpkgs#nixos-rebuild -- switch \
  --flake path:.#ainigma-data \
  --build-host ainigma-prod-data \
  --target-host ainigma-prod-data \
  --elevate=sudo
```

### Supabase secrets and host replacement

`infra/nix/supabase.staging.env` is the canonical staging configuration: SOPS encrypts secrets
for both the data-host SSH host key and a dedicated operator recovery age key,
while ordinary settings remain readable. Keep the recovery private key outside
the repository, and never regenerate existing Supabase passwords, JWT keys, or
encryption keys during replacement.

`CERTBOT_EMAIL` and `SUPABASE_PUBLISHABLE_KEY` stay in plaintext in that same
file. The flake reads only those two literal, unquoted settings through
`supabase-public.nix`; it never decrypts the document or imports the complete
dotenv into a build. These values must not be duplicated in Pulumi or the Nix
host module. A publishable-key change requires a web rebuild and deployment.

Use `sops edit infra/nix/supabase.staging.env` for edits. Do not manually replace
an encrypted field with plaintext: the file's encryption policy and MAC must
remain consistent. Changing `infra/.sops.yaml` alone does not convert existing
encrypted values, and `sops updatekeys` changes recipients, not the encryption
selection policy. Policy changes require a verified decrypt/re-encrypt operation.
Never write a fully decrypted dotenv into the repository or the Nix store.

A production host must explicitly select `supabase.production.env`, with its
own SOPS recipients. `infra/.sops.production.yaml` defines production
recipients and rules for Supabase, worker, and optional front secrets. The
environment-aware import helper writes the production file using this policy;
the production worker secret files are created by `worker-secrets:sync`. NixOS
never falls back to staging. The age-key bootstrap collects production host
keys through the `ainigma-prod-*` SSH aliases.

Generate or rotate the recovery identity locally:

```sh
mkdir -p ~/.config/sops/age && chmod 700 ~/.config/sops/age
nix shell nixpkgs#age -c age-keygen \
  -o ~/.config/sops/age/ainigma-recover-new.txt
chmod 600 ~/.config/sops/age/ainigma-recover-new.txt
grep '^# public key:' ~/.config/sops/age/ainigma-recover-new.txt
```

Replace the appropriate recovery recipient in the environment's SOPS file
(`&ainigma-recover` in `.sops.yaml`, `&ainigma-prod-recover` in
`.sops.production.yaml`), optionally append
the new private key to `~/.config/sops/age/keys.txt`, then re-encrypt and verify:

```sh
cat ~/.config/sops/age/ainigma-recover-new.txt >> ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt

export SOPS_AGE_KEY_FILE=~/.config/sops/age/ainigma-recover-new.txt
./infra/nix/scripts/import-supabase-env.sh staging ainigma-staging-data
sops -d infra/nix/supabase.staging.env >/dev/null
```

The import script retains the recovery recipient and derives the new host
recipient from SSH. For production, source its operator environment and import
from the production data host:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
./infra/nix/scripts/import-supabase-env.sh production
sops -d infra/nix/supabase.production.env >/dev/null
```

Review and commit the matching environment's SOPS config, environment file, and
worker secret files when changed. After recipient changes, source the matching
operator environment and run `sops updatekeys infra/nix/supabase.<environment>.env`.
NixOS
decrypts the result to `/run/secrets/supabase.env` and starts Supabase only
when that file and the mounted Cinder volume are available. Database state,
storage, and caches live under `/var/lib/ainigma/supabase` on that volume.
On a fresh host, after the volume is mounted, initialize the persistent
environment using the one-time bootstrap sequence above. The initializer
creates `/var/lib/ainigma/supabase` itself if tmpfiles has not run yet, refuses
to write unless `/var/lib/ainigma` is actually mounted, and refuses to replace
an existing `.env`.

Remote `nixos-rebuild --target-host` transfers only the encrypted SOPS files.
sops-nix decrypts the Supabase environment during activation on `ainigma-data`
with its host SSH key. The operator's age private key is not sent to the host.

The data host uses stable `podman-compose` once it satisfies the minimum in
`flake.nix`, otherwise the locked unstable package. Updating either Supabase's
packaged Compose tree or its secret restarts the exact service automatically.

The external access worker uses the selected encrypted top-level YAML file
(currently `infra/nix/secrets/workers/staging/data/ainigma_external_access_worker_staging.yaml`):
the SOPS entrypoint exports all top-level scalar values to the worker process,
so the environment stays aligned with the Rust crate without duplicating its
variable list in NixOS configuration. Each deployed worker gets its own SOPS
file, encrypted only to that worker's host and the recovery key. Changing
`ainigma.externalAccessWorker.sopsFile` changes the complete environment. The
Supabase ports `8000` and `5432` remain private.

The entrypoint decrypts the selected file at service start. Its SOPS
`SOPS_AGE_KEY_CMD` invokes the pinned `ssh-to-age` package to derive a transient
age identity from `/etc/ssh/ssh_host_ed25519_key`; the private age identity is
passed directly to SOPS and is not written to disk. SOPS passes the complete
environment to a fixed wrapper command; `setpriv` then switches to the worker
user and enables `no-new-privs` before executing the Rust process. This lets
the worker run with `no-new-privs` while allowing the short-lived root
bootstrap to change credentials. The systemd unit leaves `NoNewPrivileges`
disabled for that bootstrap; `setpriv` enables it on the worker before exec.
The unit retains `RestrictSUIDSGID` and its other service sandbox restrictions.

`worker-secrets:sync` only edits these encrypted files in the operator's
checkout; it does not send credentials to a host. Review and commit the changed
SOPS file, then activate the relevant host configuration. For the external
access worker, `ainigma-data.nix` already selects its staging file, so deploy
`ainigma-data` with the `nixos-rebuild --target-host` command above. The flake
source transfers the encrypted SOPS input, not the operator's private age key.
The external worker's entrypoint decrypts that file on the data host at service
start using its SSH host key as described above.
For `ainigma-worker`, the NixOS configuration selects separate encrypted files
for the ingress and sandbox-worker database URLs. `enable = true` deploys these
secrets and starts the sandbox lifecycle worker; `admissionEnabled = false`
keeps the ingress listener disabled. The generated files alone do not activate
services. Automatic upgrades read the repository's default GitHub branch, so
changes must be committed and merged there before relying on
`nixos-upgrade.service`.

Inspect the service with:

```sh
sudo systemctl status ainigma-external-access-worker
sudo journalctl -u ainigma-external-access-worker -f
```

Local development continues to use the Supabase CLI and the Rust binary
directly, so the local database URL can point at the CLI-managed PostgreSQL:

```sh
vp exec supabase start
DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
  cargo run -p ainigma-external-access-worker -- poll
```

The root flake exposes explicit outputs for the native
`external-access-worker`, `ingress-worker`, `sandbox-worker`, and `web`
packages. It also exposes `external-access-worker-image` for deployments that specifically
need an archive and `external-access-worker-local-image` as a streaming loader;
the NixOS host does not need to import or run either image.

Build a worker or web package explicitly for the target Linux system:

```sh
nix build .#packages.x86_64-linux.external-access-worker
nix build .#packages.x86_64-linux.ingress-worker
nix build .#packages.x86_64-linux.sandbox-worker
nix build .#packages.x86_64-linux.web
nix build .#packages.aarch64-linux.web
nix build .#packages.x86_64-linux.front-nginx-config
nix build .#packages.aarch64-linux.front-nginx-local
nix build .#packages.aarch64-linux.front-nginx-local-image
```

The `web` output is the Astro/Node bundle consumed by `ainigma-front`, together
with the production `node_modules` and Node in `bin/node` that the standalone
server imports at runtime, so the output starts the service on its own. Local
development instead runs `vp run dev`; pure deployment builds compile the
staging `PUBLIC_*` settings declared in `flake.nix`.

Deploying a changed `web` or worker package with `nixos-rebuild switch` changes
that service's store path, so systemd restarts only the affected unit. SOPS
templates likewise restart or reload their declared consumers after rotation.

Manually maintained artifact hashes and container digests live in `pins` at the
top of `flake.nix`. Flake input hashes remain in `flake.lock`; Cargo and npm
dependency hashes and package versions remain in their authoritative lockfiles
and manifests, and the Nix packages derive them there.

`front-nginx-config` is the generated production Nginx configuration from the
typed `ainigma.front` options. It can be exported independently of the full
OpenStack image; the output contains runtime paths for ACME and the SOPS
htpasswd file, not their secret contents. `front-nginx-local` is generated from
the same module for Compose, with only its ports and upstream topology changed;
the local image contains no separately maintained Nginx configuration.

The self-hosted PostgREST instance is configured with `PGRST_DB_SCHEMAS=public`; the application
schema remains reachable only through explicitly granted RPCs and RLS policies. Database
migrations are not run automatically by `supabase.service`: apply the repository migrations from
a trusted administration machine over a protected PostgreSQL connection, for example with
`vp exec supabase db push --db-url ... --include-roles`. Do not expose the database ports publicly.

`--include-roles` cannot narrow Vault: its objects and grants belong to `supabase_admin`, and
PostgreSQL only lets the grantor remove its grant. Apply
`supabase/vault_access.sql` through `vp run supabase:vault` with an explicit owner URL and
`PGPASSFILE` (or `PGPASSWORD`) after the push; the package script calls `supabase db query`, and the
SQL's atomic postcondition aborts the deployment when the narrowing did not take effect. See
[`supabase/README.md` § Vault access](../../supabase/README.md#vault-access).

Automatic host deployment reads the root `flake.nix` from the repository's default GitHub branch. Merge this configuration there before relying on `nixos-upgrade.service`.

## Configuring `ainigma-front`

`ainigma-front` is the public edge host. It builds the Astro application with
the repository's pinned npm dependency graph, runs the resulting standalone
Node server as `ainigma-web`, and runs Nginx in front of it. Nginx terminates
HTTPS with NixOS ACME certificates, accepts only TLS 1.3, applies the outer
HTTP/TCP limits, proxies the Supabase API/WebSocket paths to the private data
host, and forwards TCP `31337` to the private worker-ingress host.
The API vhost returns a static JSON `403` for ordinary HTTP requests instead
of redirecting them; only its ACME challenge path is served over HTTP.
Both HTTPS vhosts apply the invariant browser-security headers at Nginx so they
also cover errors and static assets. HSTS is scoped to each exact hostname;
`includeSubDomains` must not be enabled until every sibling hostname has an
explicit HTTPS-only contract. Astro owns request-specific cache, Supabase auth,
trace, and API response headers.

Before building a front image, generate the deployment inventory above and review
the public settings in `supabase.staging.env`:

- `CERTBOT_EMAIL` → `acmeEmail` — the real ACME account email;
- `SUPABASE_PUBLISHABLE_KEY` → the web package's public setting — the staging
  key (safe to embed in the public browser bundle).

The data and worker upstream addresses come from `deployments/staging.json`; the host
configuration supplies ports `8000` and `31337` respectively.

## Challenge ingress rollout

The shared-VM two-container procedure and endpoint matrix are in
[CHALLENGE_LINUX_PILOT.md](CHALLENGE_LINUX_PILOT.md). The temporary rootless
Podman backend does not require nested virtualization and can run on the cPouta
worker VM. The alternative SmolVM backend still requires native `/dev/kvm`.

The flake exposes explicit `ingress-worker` and Podman-only `sandbox-worker`
packages. A future SmolVM deployment needs its own feature-enabled package.
Both services are declared by `modules/challenge-workers.nix`. The current
`ainigma-worker.nix` selects the crate-required database credentials from
separate host-recipient SOPS files and keeps ingress admission disabled. The
protected Unix socket is under `/run/ainigma-challenge`, uses fixed service
UIDs 620/621 for reciprocal peer checks, and the sandbox worker receives an
explicit disjoint loopback port range.

Before the private pilot, apply and test the declarative schema, complete the
credential and worker-binding backfills, configure the stable registration in
the worker-login Pulumi stack, and review the current host settings:

```nix
ainigma.challengeWorkers = {
  enable = true;
  admissionEnabled = false;
  ingressSopsFile = ../secrets/workers/staging/worker/ainigma_ingress_staging_host01.yaml;
  sandboxWorkerSopsFile = ../secrets/workers/staging/worker/ainigma_instance_worker_staging_host01.yaml;
};
```

With the database endpoint still disabled, verify rootless Podman, cgroup v2,
subordinate UID/GID mappings, service UIDs, socket permissions, port ownership,
and admission denial all fail closed.
Then enable one reviewed local endpoint and set `admissionEnabled = true`. Enable only the
Pulumi `challengeWorkerIngressEnabled` private rule and exercise it from the
front host while the public gate and front listener remain off. The full-chain
Linux pilot may enable the front listener while the public security-group gate
remains closed. Do not enable the main Pulumi `challengeIngressEnabled` rule
until the transport-encryption blockers documented in the pilot runbook are
resolved.

Nginx keeps the existing classroom-NAT allowance of 64 connections per source
IP, supports half-close, disables upstream replay, and leaves a five-minute
margin beyond the two-hour policy ceiling. Its 4,096 connection budget accounts
for both sides of 1,024 proxied challenge sessions plus web/API headroom.

Rollback first disables the public and private challenge reachability flags and the registered
endpoint so no new public admission can arrive. Leave the ingress process up
while its bounded live sessions drain, then set worker `admissionEnabled =
false` to stop it. The sandbox worker continues durable lifecycle cleanup throughout.
Do not disable the whole worker module, delete registrations, rotate identities,
or remove retained credentials as part of rollback.

The staging Basic Auth password is generated by the main Pulumi stack. After
`pulumi up`, synchronize only its bcrypt hash into the front-host SOPS file:

```sh
vp -C infra/pulumi run front-secrets:sync staging
```

The committed staging encrypted file is readable only by the front host and recovery
recipients. `sops-nix` installs it as a root-owned runtime secret readable by
Nginx; neither the plaintext password nor hash enters the Nix store. The
checked-in fail-closed placeholder rejects every login until the first sync.
Retrieve the plaintext once from Pulumi and put it in the password manager as
described in `infra/pulumi/README.md`.

The canonical flake is at repository root; the NixOS modules and image
definitions remain under `infra/nix`. Build the front image from the root:

```sh
nix build .#packages.x86_64-linux.front-image
# Explicit staging image:
nix build .#packages.x86_64-linux.front-staging-image
```

Pulumi creates the front and worker instances alongside `ainigma-data`, keeps
the data and worker hosts private, and attaches the only floating IP to the
front instance. Set the A records for `staging.ainigma.ouspg.org`,
`api.staging.ainigma.ouspg.org`, and `challenge.staging.ainigma.ouspg.org`
manually to the front address.

## Updating Supabase

Check the configured self-hosted release against Supabase's latest coordinated
release tags without changing any files:

```sh
./infra/nix/scripts/check-supabase-version.sh
```

Review the self-hosting changelog and take a database backup. Then change the
`self-hosted/v...` tag in `flake.nix`, refresh only that input, and update the
repository digests in `pins.containerImages.supabase` for the images referenced
by the new release:

```sh
nix flake update supabase --flake .
```

The package derives component tags from that release's `docker-compose.yml`,
adds the corresponding immutable digests, and fails if either set is incomplete.
Do not update individual component tags: each self-hosted release is one
coordinated Compose bundle.

## SSH

```bash
ssh ainigma-prod-front
```

## SSH to private hosts through the front VM

Pulumi installs the environment-specific public key for `cloud-user` on each
host. SSH agent forwarding is disabled in the NixOS base configuration. Use
`ProxyJump` instead; the local SSH client authenticates to both hosts with the
same private key, while the front VM only provides the TCP jump.

Replace the placeholder addresses with the Pulumi outputs:

```sshconfig
Host ainigma-prod-front
  HostName <FRONT_FLOATING_IP>
  User cloud-user
  IdentityFile ~/.ssh/id_ainigma_prod
  IdentitiesOnly yes

Host ainigma-prod-data
  HostName <DATA_PRIVATE_IP>
  User cloud-user
  IdentityFile ~/.ssh/id_ainigma_prod
  IdentitiesOnly yes
  ProxyJump ainigma-prod-front

Host ainigma-prod-worker
  HostName <WORKER_PRIVATE_IP>
  User cloud-user
  IdentityFile ~/.ssh/id_ainigma_prod
  IdentitiesOnly yes
  ProxyJump ainigma-prod-front
```

For staging, use the corresponding `ainigma-staging-*` aliases and staging key.

After `pulumi up`, the private addresses are available in the `dataServer` and
`workerServerOutput` outputs. The front address is in `frontServerOutput`.
The corresponding hosts can then be rebuilt remotely:

```sh
nix run nixpkgs#nixos-rebuild -- switch \
  --flake path:.#ainigma-front \
  --build-host ainigma-prod-front \
  --target-host ainigma-prod-front \
  --elevate=sudo

nix run nixpkgs#nixos-rebuild -- switch \
  --flake path:.#ainigma-data \
  --build-host ainigma-prod-data \
  --target-host ainigma-prod-data \
  --elevate=sudo
```

Use the same command with `ainigma-prod-worker` after a worker-specific NixOS
configuration is added.
