# Infrastructure

Pulumi provisions CSC cPouta resources and NixOS configures the hosts.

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
pulumi -C infra/pulumi stack init dev
# Required Cinder volume size in GiB:
pulumi -C infra/pulumi config set dataVolumeSizeGb <SIZE_GB> # (currently set to 40GB)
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

Pulumi uploads the private base QCOW2 from `infra/nix/result`. An unchanged SHA-256 digest is not uploaded again. Existing matching images outside Pulumi state must be imported explicitly. The same base image is currently used for the front, worker, and Supabase hosts; role-specific images can be introduced later without changing the network layout.

Pulumi creates three private-network VMs: `ainigma-front`, `ainigma-worker`, and the existing `ainigma-data` Supabase host. The only floating IP is attached to the front host. The front security group permits public HTTP/HTTPS/challenge traffic; the worker and Supabase security groups permit only the required private connections. DNS records are managed manually.

The protected `ainigma-data` Cinder volume is retained if it is removed from Pulumi or the VM is replaced. Its attachment requests `/dev/vdb`; verify the reported `dataServer.dataVolume.device` output before deploying the NixOS mount. The base-only worker flavor is sufficient for bootstrap, but it must be resized or the project quota increased before admitting multiple microVMs. Never commit credentials.

CSC documents the current flavor and quota values here: <https://docs.csc.fi/cloud/pouta/vm-flavors-and-billing/>. Verify the project-specific list with `openstack flavor list` before deployment.
