# Infrastructure

Pulumi provisions CSC cPouta resources and NixOS configures the hosts.

Worker database logins use the separate [worker-logins project](worker-logins/README.md).
It connects through SSH/direct Postgres and can rotate credentials without an
OpenStack deployment. Application grants remain owned by Supabase schemas.

## Add Pulumi in NixOS with Node support:

```bash
nix profile add nixpkgs#pulumi-bin
set -x PULUMI_IGNORE_AMBIENT_PLUGINS true # Ignore some warnings related to bin locations
```

## Get application secrets from CSC (https://pouta.csc.fi/dashboard/identity/application_credentials/)

1. Create Application Credential for the intended project
2. Download `clouds.yaml`
3. Store it securely, e.g. macOS Keychain or simply locally with some extra permission restrictions (not so secure)

```sh
mkdir -p ~/.config/openstack
chmod 700 ~/.config/openstack
chmod 600 ~/.config/openstack/clouds.yaml
```

```sh
# Load OpenStack OS_* credentials or select a clouds.yaml profile.
set -x OS_CLOUD openstack # Setting env in fish, use cloud named as `openstack` which is the default by csc.fi
pulumi login --local # State in local storage
pulumi -C infra/pulumi stack init staging
# Required Cinder volume size in GiB:
pulumi -C infra/pulumi config set dataVolumeSizeGb <SIZE_GB> # (currently set to 40GB)
# Staging Basic Auth is stable until this version is deliberately incremented.
pulumi -C infra/pulumi config set frontBasicAuthUsername tester
pulumi -C infra/pulumi config set frontBasicAuthPasswordVersion 1
# The default staging split consumes 7 vCPUs:
# Supabase 4 vCPU / ~7.8 GiB, front 1 vCPU / ~0.9 GiB, worker 2 vCPU / ~1.9 GiB.
pulumi -C infra/pulumi config set supabaseFlavor standard.large
pulumi -C infra/pulumi config set frontFlavor standard.tiny
pulumi -C infra/pulumi config set workerFlavor standard.small
# Restrict front-host SSH to the administrator's address before deployment.
pulumi -C infra/pulumi config set sshCidr <ADMIN_IP>/32
pulumi -C infra/pulumi preview
pulumi -C infra/pulumi up \
  --logtostderr \
  --verbose 3
```

The update requires `htpasswd` locally (`apache2-utils` on Debian/Ubuntu,
`apacheHttpd` on Nix). Pulumi generates a stable 32-character password and
stores it encrypted in stack state. After a successful update, deploy only its
bcrypt hash to the front host's SOPS file:

```sh
npm --workspace infra/pulumi run front-secrets:sync -- staging
pulumi -C infra/pulumi stack output frontBasicAuthPassword --stack staging --show-secrets
```

Put the displayed password in the team's password manager. Normal updates preserve both the
password and bcrypt hash. Increment `frontBasicAuthPasswordVersion`, apply, sync
SOPS and redeploy NixOS only when intentionally rotating the credential.

After the Supabase schemas and their capability roles are deployed, apply the
separate [worker-login stack](worker-logins/README.md), then synchronize its
credentials into the environment- and host-specific SOPS files:

```sh
vp -C infra/pulumi run worker-secrets:sync -- staging
```

Redeploy or restart the affected NixOS worker services after synchronization so
they consume the updated credentials. Re-running the command is idempotent and
does not rotate passwords.

The main stack normally uses the configured immutable base-image digests and
does not read `infra/nix/result`. This keeps ordinary previews and updates
working after Nix garbage-collects the build result. To publish a rebuilt image,
run the explicit command while the QCOW2 exists:

```sh
npm --workspace infra/pulumi run base-image:publish -- --stack staging
```

The command hashes the local file, updates only the Glance image, verifies its
Glance checksum, and records the new digests in stack configuration. It restores
the previous digest configuration if the targeted update fails before Pulumi
records the new image. It deliberately does not update dependent VMs. Review the
result, then use a normal full `pulumi up --stack staging` to roll out the new
image. Use `--image <path>` only to override `baseImagePath` for that publication.
Existing matching images outside Pulumi state must be imported explicitly.

> [!WARNING]
> Rolling out a rebuilt image replaces the VMs without preserving incremental
> changes made outside their NixOS configuration.

The same base image is currently used for the front, worker, and Supabase hosts;
role-specific images can be introduced later without changing the network layout.

`pulumi up` also writes non-secret deployment addresses directly from typed
resource outputs to `infra/nix/deployments/<environment>.json`. Review that file after a
successful update, before the separate NixOS deployment:

```sh
git diff -- infra/nix/deployments/
```

Review and commit the generated inventory, as NixOS reads it as a pure source input.

The `staging` stack writes `staging.json`; the `production` stack writes
`production.json`. Unknown stacks are rejected.

Use one owning stack per environment; production addresses are never copied from
staging. The existing NixOS front host remains explicitly staging-only.
The inventory resource never writes during preview and does not deploy NixOS.
It runs on every update to repair missing local files, but preserves unchanged
files. See the
[inventory and host deployment workflow](../nix/README.md).

Pulumi creates three private-network VMs: `ainigma-front`, `ainigma-worker`, and the existing `ainigma-data` Supabase host. The only floating IP is attached to the front host. The front security group permits public HTTP/HTTPS/challenge traffic; the worker and Supabase security groups permit only the required private connections. DNS records are managed manually.

The protected `ainigma-data` Cinder volume is retained if it is removed from Pulumi or the VM is replaced. Its attachment requests `/dev/vdb`; verify the reported `dataServer.dataVolume.device` output before deploying the NixOS mount. The base-only worker flavor is sufficient for bootstrap, but it must be resized or the project quota increased before admitting multiple microVMs. Never commit credentials.

CSC documents the current flavor and quota values here: <https://docs.csc.fi/cloud/pouta/vm-flavors-and-billing/>. Verify the project-specific list with `openstack flavor list` before deployment.

## Type checking and verification

This workspace enables TypeScript's entire `strict` family plus whatever there is to enforce it further.
Dependencies are checked too (`skipLibCheck: false`). ESM imports and Node's erasable TypeScript
syntax are enforced. These settings apply to infrastructure code and its tests.

```sh
npm run infra:typecheck
npm --workspace infra/pulumi run test:deployment
PULUMI_INTEGRATION_TESTS=1 SOPS_INTEGRATION_TESTS=1 \
  npm --workspace infra/pulumi run test:deployment
SOPS_INTEGRATION_TESTS=1 npm --workspace infra/pulumi run test:worker-logins
```

The integration tests check the real inventory and Basic Auth command
resources using isolated temporary state and files. without touching OpenStack.
