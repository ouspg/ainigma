{
  lib,
  deploymentEnvironment ? "staging",
  ...
}:
let
  artifactBuilderSecretFile =
    if deploymentEnvironment == "staging" then
      ../secrets/workers/staging/worker/ainigma_artifact_builder_staging_host01.yaml
    else
      ../secrets/workers/production/worker/ainigma_artifact_builder_production_host01.yaml;
  artifactBuilderSecretsReady = builtins.pathExists artifactBuilderSecretFile;
in
{
  imports = [
    ../modules/base.nix
    ../modules/challenge-workers.nix
    ../modules/artifact-builder.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-worker";
  # base.nix disables OpenSSH's automatic firewall rule; keep SSH reachable
  # through the front host's port-22 OpenStack security-group rule.
  networking.firewall.allowedTCPPorts = [ 22 ];

  # The ingress and sandbox worker have separate database identities.
  ainigma.challengeWorkers = {
    enable = true;
    admissionEnabled = deploymentEnvironment == "production";
    ingressSopsFile =
      if deploymentEnvironment == "staging" then
        ../secrets/workers/staging/worker/ainigma_ingress_staging_host01.yaml
      else
        ../secrets/workers/production/worker/ainigma_ingress_production_host01.yaml;
    sandboxWorkerSopsFile =
      if deploymentEnvironment == "staging" then
        ../secrets/workers/staging/worker/ainigma_instance_worker_staging_host01.yaml
      else
        ../secrets/workers/production/worker/ainigma_instance_worker_production_host01.yaml;
  }
  // lib.optionalAttrs (deploymentEnvironment == "production") {
    isolationProfile = "setuid-exercise";
    maxSandboxes = 16;
    maxInflightProvisions = 2;
    sandboxMemoryMiB = 128;
    totalSandboxCpus = 16;
    totalSandboxMemoryMiB = 2048;
    totalSandboxStorageGiB = 64;
  };

  # An encrypted credential file from the Pulumi sync activates the builder.
  ainigma.artifactBuilder = {
    enable = artifactBuilderSecretsReady;
    sopsFile = if artifactBuilderSecretsReady then artifactBuilderSecretFile else null;
  };

  # Preserve the existing operator Podman range without sharing IDs with the
  # sandbox worker.
  users.users.cloud-user = lib.mkIf (deploymentEnvironment == "production") {
    subUidRanges = [
      {
        startUid = 100000;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 100000;
        count = 65536;
      }
    ];
  };

  # Keep the module's 200000 range. The added 500000 range covers twenty
  # 65536-ID Podman user namespaces.
  users.users.ainigma-sandbox-worker = lib.mkIf (deploymentEnvironment == "production") {
    subUidRanges = lib.mkForce [
      {
        startUid = 200000;
        count = 131072;
      }
      {
        startUid = 500000;
        count = 1310720;
      }
    ];
    subGidRanges = lib.mkForce [
      {
        startGid = 200000;
        count = 131072;
      }
      {
        startGid = 500000;
        count = 1310720;
      }
    ];
  };

  # Sixteen containers may each use 128 tasks; leave room for Podman helpers.
  systemd.services.ainigma-sandbox-worker = lib.mkIf (deploymentEnvironment == "production") {
    serviceConfig.TasksMax = 4096;
  };
}
