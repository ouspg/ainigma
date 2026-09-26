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

  # Suspended until crates/ainigma-artifact-builder/assignments can be committed:
  # without those sources the production worker configuration cannot be evaluated
  # from the Git flake source, so every nixos-upgrade run would fail. Remove this
  # override to resume automatic upgrades.
  system.autoUpgrade.enable = lib.mkForce false;

  # The ingress and sandbox worker have separate database identities.
  ainigma.challengeWorkers = {
    enable = true;
    admissionEnabled = deploymentEnvironment == "production";
    # Assignment images serve on 1337 (`socat
    # TCP-LISTEN:1337` in
    guestPort = 1337;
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

  # Sixteen containers may each use 128 tasks; leave room for Podman helpers.
  systemd.services.ainigma-sandbox-worker = lib.mkIf (deploymentEnvironment == "production") {
    serviceConfig.TasksMax = 4096;
  };
}
