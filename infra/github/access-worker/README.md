# GitHub App and OAuth automation

```txt
manifest / bash
       │
bootstrap once
       ↓
GitHub App
APP_ID + private key
       │
┌─────────┼─────────┐
↓         ↓         ↓
org-a     org-b     org-c
install   install   install
│         │         │
IAT       IAT       IAT
│         │         │
└────── worker ─────┘
```

## OCI access-worker image

This directory intentionally has no separate flake; use the repository root
flake for all worker builds.

The repository root `flake.nix` builds a small Linux OCI image for Podman. The
default root package remains the NixOS image; the worker package and image are
also exposed explicitly.

The NixOS `ainigma-data` host runs the `worker` derivation directly as a
systemd service. This image output is retained for non-Nix deployments and
local container testing; it is not required for local Supabase CLI development.

```sh
# On a native Linux host, #image selects the matching supported architecture.
nix build .#external-access-worker-image
podman load < result
```

The flake exposes both `x86_64-linux` and `aarch64-linux`. Build an explicit
target when the host is macOS or when using a remote Linux builder:

```sh
nix build .#packages.aarch64-linux.external-access-worker-image
# or:
nix build .#packages.x86_64-linux.external-access-worker-image
podman load < result
```

On Apple Silicon, build the `aarch64-linux` image on an ARM64 Linux VM or
remote Nix builder; the macOS host itself is not the Linux image builder.

The image runs `poll --watch --interval-seconds 30` by default. Pass `poll`
after the image name for a one-shot pass over all queued work.

### Configure and run

Store the worker configuration in an encrypted SOPS dotenv or YAML file. It
needs `DATABASE_URL` and either `GITHUB_TOKEN`, or the GitHub App client ID
(or numeric App ID), installation ID, and private key. See the
[worker README](../../../crates/ainigma-external-access-worker/README.md) for all
options. If `GITHUB_APP_PRIVATE_KEY_PATH` is used, mount the PEM at that path
in the container; an inline `GITHUB_APP_PRIVATE_KEY` can instead stay in the
encrypted SOPS file.

For YAML used with `sops exec-env`, keep the environment variables at the
top level as scalar values. Nested mappings cannot be exported as environment
variables. The container does not run database fixtures or setup commands;
use the crate's separate test commands for those.

The database must be reachable from the Podman network and the `DATABASE_URL`
login must be a member of `ainigma_external_provisioning_worker`. That role
limits the worker to its provisioning RPCs.

Mount the encrypted file read-only and mount the age identity as a Podman
secret:

```sh
podman secret create ainigma-access-worker-age-key /secure/path/age-key.txt

podman run --rm --name ainigma-external-access-worker \
  --secret ainigma-access-worker-age-key,type=mount,target=/run/secrets/sops-age-key \
  --volume "./secrets/worker.env:/run/secrets/worker.env:ro,Z" \
  --env SOPS_SECRETS_FILE=/run/secrets/worker.env \
  --env SOPS_AGE_KEY_FILE=/run/secrets/sops-age-key \
  --env RUST_LOG=info \
  localhost/ainigma-external-access-worker:latest
```

`SOPS_AGE_KEY_FILE` is only the path to the mounted identity. At startup,
`sops exec-env` decrypts the configuration in memory and replaces itself with
the worker; no plaintext dotenv file is written to the image or container
layer. The decrypted database and GitHub values remain in the worker process
for its lifetime, so do not pass their values with `podman --env`.

## Credentials

Create

```sql ROLE ainigma_external_access_worker_prod
  LOGIN INHERIT
  NOSUPERUSER
  NOCREATEDB
  NOCREATEROLE
  NOREPLICATION
  NOBYPASSRLS;
GRANT ainigma_external_provisioning_worker
  TO ainigma_external_access_worker_prod;
```

Add password:

```sql
ALTER ROLE ainigma_external_access_worker_prod
  PASSWORD '<generated-password>';
```

Safer approach:

1. Create the role without a password in the SQL Editor.
2. Connect with `psql` using an admin connection.
3. Run:

```text
\password ainigma_external_access_worker_prod
```

`psql` prompts for the password without putting it in command history.

Generate it with:

```sh
openssl rand -hex 32
```

Then store the password only in your deployment secret store/SOPS file. The worker’s `DATABASE_URL` necessarily contains the credential, so that value must also remain server-side.
