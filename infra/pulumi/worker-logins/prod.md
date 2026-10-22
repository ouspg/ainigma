First, open a terminal and keep this production DB tunnel running:

```sh
ssh -N -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L 127.0.0.1:15432:127.0.0.1:5432 ainigma-prod-data
```

In another terminal, from the repository root, load the production SOPS recovery environment and configure the Pulumi stack:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
cd infra/pulumi/worker-logins

pulumi stack select production

pulumi config set postgresql:host 127.0.0.1 --stack production
pulumi config set postgresql:port 15432 --stack production
pulumi config set postgresql:username \
  "$(sops -d ../../nix/supabase.production.env | sed -n 's/^POOLER_TENANT_ID=/postgres./p')" \
  --stack production
pulumi config set postgresql:sslmode disable --stack production
```

Set Pulumi’s admin DB password from the production Supabase `POSTGRES_PASSWORD`—this is **not** one of the generated worker passwords:

```sh
sops -d ../../nix/supabase.production.env |
  sed -n 's/^POSTGRES_PASSWORD=//p' |
  pulumi config set --secret postgresql:password --stack production
```

Pulumi accepts the value on stdin and stores it encrypted with `--secret`. [Pulumi config docs](https://www.pulumi.com/docs/iac/concepts/config/), [Pulumi secrets docs](https://www.pulumi.com/docs/iac/concepts/secrets/)

Configure the production logins, including the artifact builder. These
`passwordVersion` values are for initial creation; don’t reset an existing
version to `1` later. The checked-in stack configuration also registers the
artifact-builder host and its exact `1.0.1` instance / `1.0.2` artifact support, plus
the existing instance and ingress logins as worker hosts. Production
infrastructure enables the front and worker challenge security-group rules.

```sh
pulumi config set --path 'workers.ainigma_external_access_worker_production.profile' github --stack production
pulumi config set --path 'workers.ainigma_external_access_worker_production.passwordVersion' 1 --stack production

pulumi config set --path 'workers.ainigma_instance_worker_production_host01.profile' instance_worker --stack production
pulumi config set --path 'workers.ainigma_instance_worker_production_host01.passwordVersion' 1 --stack production

pulumi config set --path 'workers.ainigma_ingress_production_host01.profile' ingress --stack production
pulumi config set --path 'workers.ainigma_ingress_production_host01.passwordVersion' 1 --stack production

pulumi config set --path 'workers.ainigma_artifact_builder_production_host01.profile' artifact_builder --stack production
pulumi config set --path 'workers.ainigma_artifact_builder_production_host01.passwordVersion' 1 --stack production
```

If production’s worker capability roles have not been installed yet, apply them to the linked production Supabase project first using the repo’s Supabase workflow. Then preview and apply the logins:

```sh
pulumi preview --refresh --stack production
pulumi up --refresh --stack production
```

The artifact builder also needs an active verifier pepper. Query
`private.assignment_verifier_peppers` through the production DB tunnel and use
an active `pepper_key_id`. If none exists, create a random Vault secret and
register it with `private.register_assignment_verifier_pepper` using the
maintenance role before syncing. `FLAG_SALT` is generated once by the sync and
retained in the encrypted host file. Do not change it for a normal password
rotation.

With the admin database connection from the tunnel, the one-time pepper SQL is:

```sql
with secret as (
  select vault.create_secret(
    encode(extensions.gen_random_bytes(32), 'hex'),
    'ainigma-assignment-verifier-pepper-production',
    'Production assignment verifier pepper',
    null
  ) as id
)
select private.register_assignment_verifier_pepper(id) as pepper_key_id
from secret;
```

Run it only when there is no active pepper; retain the returned UUID for the
secret sync. The secret value remains in Vault and is not printed.

From the repository root, set the pepper ID and sync the generated credentials
into encrypted Nix secrets. The sync rejects a missing or malformed ID:

```sh
cd /Users/nicce/teaching/ainigma
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/production/environment.sh"
export AINIGMA_VERIFIER_PEPPER_KEY_ID='<ACTIVE_PEPPER_UUID>'

vp -C infra/pulumi run worker-secrets:sync production
unset AINIGMA_VERIFIER_PEPPER_KEY_ID
git status --short
git diff --check
```

The four expected files are:

```text
infra/nix/secrets/workers/production/data/ainigma_external_access_worker_production.yaml
infra/nix/secrets/workers/production/worker/ainigma_instance_worker_production_host01.yaml
infra/nix/secrets/workers/production/worker/ainigma_ingress_production_host01.yaml
infra/nix/secrets/workers/production/worker/ainigma_artifact_builder_production_host01.yaml
```

Commit the artifact-builder assignment files and the encrypted worker file
before building the NixOS host. The worker module activates only when that
encrypted file is present in the Git source. Its assignment source is packaged
into an immutable Nix store path and mounted read-only, while the builder and
sandbox worker share the same rootless Podman store on the worker host.

After reviewing the changes, deploy the two Nix hosts:

```sh
nix run nixpkgs#nixos-rebuild -- switch \
  --flake .#ainigma-data \
  --build-host ainigma-prod-data \
  --target-host ainigma-prod-data \
  --elevate=sudo

nix run nixpkgs#nixos-rebuild -- switch \
  --flake .#ainigma-worker \
  --build-host ainigma-prod-worker \
  --target-host ainigma-prod-worker \
  --elevate=sudo
```

The `publisher` login is **not deployed to a Nix host**. Add it only if you also need the operator credential:

```sh
cd infra/pulumi/worker-logins
pulumi config set --path 'workers.ainigma_publisher_production.profile' publisher --stack production
pulumi config set --path 'workers.ainigma_publisher_production.passwordVersion' 1 --stack production
pulumi preview --refresh --stack production
pulumi up --refresh --stack production
```

The artifact-builder service needs its host registration, active pepper, and
encrypted credentials before it starts. Host registration is managed by this
Pulumi stack. The production sandbox uses the `setuid-exercise` profile and
advertises the matching support label for Task 3B. The production ingress
endpoint, ingress service, and front TCP proxy are enabled in the checked-in
configuration, so apply the Pulumi registration before deploying the worker and
front hosts. Staging admission remains disabled.
