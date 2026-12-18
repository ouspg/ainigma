# Provision teaching hosts on CSC cPouta

For ordinary application upgrades, use [NixOS](../nix/README.md#update-a-teaching-host).
For the single-host range, use [OpenStack range setup](../nix/README.md#single-host-range).

## Deploy

From the repository root, install Pulumi with `nix profile add nixpkgs#pulumi-bin`.
Save the [CSC application credential](https://pouta.csc.fi/dashboard/identity/application_credentials/)
in `~/.config/openstack/clouds.yaml` (mode `0600`). Select its profile and the
existing state backend. Use `stack init` only for a new stack.

```sh
export OS_CLOUD=openstack
pulumi login --local
pulumi -C infra/pulumi stack select staging
```

Check [staging](Pulumi.staging.yaml) or [production](Pulumi.production.yaml)
before applying. Check project quota, available flavors (`openstack flavor list`),
Cinder size (`dataVolumeSizeGb`), image digests and the existing OpenStack key pair.
**Set `sshCidr` explicitly. Its default allows SSH from anywhere.**

```sh
pulumi -C infra/pulumi config set sshCidr "${ADMIN_IP:?set your public IPv4}/32" --stack staging
pulumi -C infra/pulumi config set sshKeyPairName ainigma-staging --stack staging
pulumi -C infra/pulumi config set sshPublicKey "$(cat ~/.ssh/ainigma-staging.pub)" --stack staging
pulumi -C infra/pulumi preview --stack staging
pulumi -C infra/pulumi up --stack staging
git diff -- infra/nix/deployments/
```

For production use `--stack production`, key pair `ainigma-prod` and
`~/.ssh/id_ainigma_prod.pub`. Only after a successful update, commit the generated
inventory and [configure SSH](../nix/README.md#provision-teaching-hosts).
Verify `dataServer.dataVolume.device` before activating the data host.

## Host secrets and deployment

Verify SSH host keys, then bootstrap the matching age recipients. Keep recovery
keys under `~/.config/sops/age/ainigma/<stack>` or the equivalent XDG directory.
Back them up outside Git.

```sh
vp -C infra/pulumi run age-keys:bootstrap staging
# Only after reviewing the proposed staging paths
vp -C infra/pulumi run age-keys:bootstrap staging --apply-paths
```

For production run `vp -C infra/pulumi run age-keys:bootstrap production` without
`--apply-paths`. Continue with [Supabase setup](../nix/README.md#supabase-secrets-and-host-replacement)
and [worker logins](worker-logins/README.md).

### Staging Basic Auth

Install `htpasswd`. Sync the hash and save the password directly to the team
password manager. Run the last command only in a private terminal.

```sh
. "${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/staging/environment.sh"
vp -C infra/pulumi run front-secrets:sync staging
pulumi -C infra/pulumi stack output frontBasicAuthPassword --stack staging --show-secrets
```

To rotate, increment `frontBasicAuthPasswordVersion`, apply Pulumi, sync again,
commit the encrypted file and redeploy front.

## Images and inventory

After [building a new QCOW2](../nix/README.md#provision-teaching-hosts), publish
it while `infra/nix/result` exists.

```sh
vp -C infra/pulumi run base-image:publish --stack staging
```

Import any matching unmanaged Glance image first. Publishing updates only the
image and digests. **The next full update can replace all three VMs.** Review
the preview and back up state before proceeding.

## Challenge ingress

Follow the [private checks, public rollout and rollback order](../nix/README.md#challenge-ingress-rollout)
before changing `challengeWorkerIngressEnabled` or `challengeIngressEnabled`.

## Type checking and verification

```sh
vp run infra:typecheck
vp -C infra/pulumi run test:deployment
PULUMI_INTEGRATION_TESTS=1 SOPS_INTEGRATION_TESTS=1 vp -C infra/pulumi run test:deployment
SOPS_INTEGRATION_TESTS=1 vp -C infra/pulumi run test:worker-logins
```
