# Infrastructure

Pulumi provisions CSC cPouta resources and NixOS configures the hosts.

Worker database logins use the separate [worker-logins project](worker-logins/README.md).
It connects through an SSH tunnel to Supavisor session mode on the data host and
can rotate credentials without an OpenStack deployment. Application grants
remain owned by Supabase schemas.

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
# Record the key pair that already exists in this OpenStack project.
pulumi -C infra/pulumi config set sshKeyPairName ainigma-staging
pulumi -C infra/pulumi config set sshPublicKey "$(cat ~/.ssh/ainigma-staging.pub)"
# Restrict front-host SSH to the administrator's address before deployment.
pulumi -C infra/pulumi config set sshCidr <ADMIN_IP>/32
pulumi -C infra/pulumi preview
pulumi -C infra/pulumi up \
  --logtostderr \
  --verbose 3
```

Production uses its own OpenStack key pair and public key. Set these while
targeting the production stack, substituting the path to its `.pub` file:

```sh
pulumi -C infra/pulumi config set sshKeyPairName ainigma-prod --stack production
pulumi -C infra/pulumi config set sshPublicKey "$(cat ~/.ssh/id_ainigma_prod.pub)" --stack production
```

The named key pair must already exist in the corresponding OpenStack project
and contain that public key. Keep the private keys outside the repository.

After the VMs are ready and the `ainigma-staging-data`,
`ainigma-staging-front`, and `ainigma-staging-worker` SSH aliases work, create
local deployment-specific SOPS age material:

```sh
vp -C infra/pulumi run age-keys:bootstrap staging
```

Configure `ainigma-prod-front`, `ainigma-prod-data`, and
`ainigma-prod-worker` SSH aliases for production, then run:

```sh
vp -C infra/pulumi run age-keys:bootstrap production
```

This collects production host SSH keys and creates production recovery
material under its own local key directory. Production SOPS encryption rules
are in `infra/.sops.production.yaml`; the production NixOS secret files and
host selection still need setup. Do not pass `--apply-paths` for production,
because that option updates staging host files.

The recovery identity is stored outside the repository under
`$XDG_CONFIG_HOME/sops/age/ainigma/<deployment>` (or `~/.config/...`). Host SSH
public keys and derived age recipients are stored beside it. On first contact,
SSH records new host fingerprints in `~/.ssh/known_hosts` and rejects changed
fingerprints on later connections. The staging command prints proposed SOPS
and Nix path updates; pass `--apply-paths` after review to apply them and
retain `.bak` files:

```sh
vp -C infra/pulumi run age-keys:bootstrap staging --apply-paths
```

This is an operator command separate from the Pulumi resource program. Follow
the [fresh deployment workflow](../nix/README.md#supabase-secrets-and-host-replacement)
and the instructions printed by the command before encrypting new secrets.

Staging Basic Auth requires `htpasswd` locally (`apache2-utils` on Debian/Ubuntu,
`apacheHttpd` on Nix). Pulumi generates a stable 32-character password and
stores it encrypted in the staging stack state. After a successful update, deploy only its
bcrypt hash to the front host's SOPS file:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/staging/environment.sh"
vp -C infra/pulumi run front-secrets:sync staging
pulumi -C infra/pulumi stack output frontBasicAuthPassword --stack staging --show-secrets
```

Put the displayed password in the team's password manager. Normal updates preserve both the
password and bcrypt hash. Increment `frontBasicAuthPasswordVersion`, apply, sync
SOPS and redeploy NixOS only when intentionally rotating the credential.

After the Supabase schemas and their capability roles are deployed, apply the
separate [worker-login stack](worker-logins/README.md), then synchronize its
credentials into the environment- and host-specific SOPS files. Source the
operator environment created by `age-keys:bootstrap` first; repeat this in each
new shell before running a SOPS sync:

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/staging/environment.sh"
vp -C infra/pulumi run worker-secrets:sync staging
```

The sync writes encrypted files into the checkout; Pulumi does not upload them
to hosts. Review and commit the changed file(s), then deploy the consuming
NixOS host. Remote deployment transfers only ciphertext. The external-access
worker secret is selected by `ainigma-data.nix`; its entrypoint decrypts it at
service start on `ainigma-data`, deriving an age identity from the host SSH key
with the pinned `ssh-to-age` package. `ainigma-worker.nix` selects the ingress
and sandbox-worker database files required by their Rust crates; ingress
admission remains disabled until its separate pilot checks pass. See the
[NixOS secret deployment workflow](../nix/README.md#supabase-secrets-and-host-replacement).

The `worker-logins` Pulumi project has its own stack state, separate from
`ainigma-infrastructure`. Initialize it once with `pulumi stack init staging`
in that project and backend; later select it with `pulumi stack select staging`.
The project derives its infrastructure StackReference from the matching
environment name, so no `infrastructureStack` setting is needed. A
`Pulumi.staging.yaml` file supplies stack configuration but does not initialize
stack state. The worker-login runbook explains the first-time prompts, including
the Pulumi secrets passphrase and the database password prompt. The capability
roles must already be installed by the Supabase schema deployment; an absent or
unsafe role fails the preflight with `worker_capability_not_eligible`. The
preflight also requires the roles to have no memberships, database settings, or
owned objects. A failed update may save generated password resources without
creating the affected login; preserve stack state and retry after fixing the
role prerequisite.

Redeploy or restart the affected NixOS worker services after synchronization so
they consume the updated credentials. Re-running the command is idempotent and
does not rotate passwords.

The main stack normally uses the configured immutable base-image digests and
does not read `infra/nix/result`. This keeps ordinary previews and updates
working after Nix garbage-collects the build result. To publish a rebuilt image,
run the explicit command while the QCOW2 exists:

```sh
vp -C infra/pulumi run base-image:publish --stack staging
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

Pulumi creates three private-network VMs: `ainigma-front`, `ainigma-worker`, and the existing `ainigma-data` Supabase host. The only floating IP is attached to the front host. The front security group permits public HTTP/HTTPS. `challengeWorkerIngressEnabled` separately permits only the front private address to reach worker port 31337; `challengeIngressEnabled` opens front port 31337 publicly and requires that private hop. The worker and Supabase security groups otherwise permit only the required private connections. DNS records are managed manually.

Keep both challenge flags false through schema application, credential
synchronization, host/endpoint registration, and worker-local checks. These
flags change network reachability only; the worker NixOS module and endpoint
registry have separate fail-closed admission switches. For the private
front-to-worker pilot, enable only `challengeWorkerIngressEnabled`. Public
rollout would enable `challengeIngressEnabled` last, but the controlled Linux
pilot keeps it false: the current challenge protocol and private service hops
still need the transport-encryption work described in
[`CHALLENGE_LINUX_PILOT.md`](../nix/CHALLENGE_LINUX_PILOT.md). Rollback clears
the private flag and `ainigma.challengeWorkers.admissionEnabled` while leaving
the VM lifecycle worker, credentials, quotas, and retained resource identities
intact.

The protected `ainigma-data` Cinder volume is retained if it is removed from Pulumi or the VM is replaced. Its attachment requests `/dev/vdb`; verify the reported `dataServer.dataVolume.device` output before deploying the NixOS mount. The cPouta worker remains useful as a disabled bootstrap/control host, but it cannot admit SmolVMs because cPouta does not expose nested virtualization. Run the native two-VM pilot on a host with `/dev/kvm`; resizing the cPouta flavor does not provide KVM. Never commit credentials.

CSC documents the current flavor and quota values here: <https://docs.csc.fi/cloud/pouta/vm-flavors-and-billing/>. Verify the project-specific list with `openstack flavor list` before deployment.

## Type checking and verification

This workspace enables TypeScript's entire `strict` family plus whatever there is to enforce it further.
Dependencies are checked too (`skipLibCheck: false`). ESM imports and Node's erasable TypeScript
syntax are enforced. These settings apply to infrastructure code and its tests.

```sh
vp run infra:typecheck
vp -C infra/pulumi run test:deployment
PULUMI_INTEGRATION_TESTS=1 SOPS_INTEGRATION_TESTS=1 \
  vp -C infra/pulumi run test:deployment
SOPS_INTEGRATION_TESTS=1 vp -C infra/pulumi run test:worker-logins
```

The integration tests check the real inventory and Basic Auth command
resources using isolated temporary state and files. without touching OpenStack.
