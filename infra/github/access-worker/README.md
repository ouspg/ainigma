# Run the GitHub access worker in Podman

For the NixOS data host, use [host deployment](../../nix/README.md) instead.
For a standalone container, run from the repository root on Linux.

## OCI access-worker image

```sh
nix build .#external-access-worker-image
podman load < result
```

For cross-host builds select `packages.x86_64-linux.external-access-worker-image`
or `packages.aarch64-linux.external-access-worker-image` on the root flake.

## Credentials

- Provision a [dedicated login](../../pulumi/worker-logins/README.md) with the
  `github` profile. The database must be reachable from the container.
- Set `DATABASE_URL` and the [GitHub App settings](../../../crates/ainigma-external-access-worker/README.md#requirements)
  in a SOPS-encrypted dotenv file. If using `GITHUB_APP_PRIVATE_KEY_PATH`,
  mount the PEM read-only at that path.
- Ensure container UID 10001 can read the mounted files. Keep credentials
  out of image layers and command arguments.

## Configure and run

Create the age secret once. Replace the sample paths before running.

```sh
podman secret create ainigma-access-worker-age-key /secure/path/age-key.txt
podman run --rm --name ainigma-external-access-worker \
  --secret ainigma-access-worker-age-key,type=mount,target=/run/secrets/sops-age-key \
  --volume "./secrets/worker.env:/run/secrets/worker.env:ro,Z" \
  --env SOPS_SECRETS_FILE=/run/secrets/worker.env \
  --env SOPS_AGE_KEY_FILE=/run/secrets/sops-age-key \
  localhost/ainigma-external-access-worker:latest
```

Default polling interval is 30 seconds. Append `poll` after the image name for one pass.
