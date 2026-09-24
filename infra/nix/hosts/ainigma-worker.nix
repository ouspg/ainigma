{ deploymentEnvironment ? "staging", ... }:
{
  imports = [
    ../modules/base.nix
    ../modules/challenge-workers.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-worker";

  # The Rust ingress and sandbox-worker crates require separate database
  # identities. Deploy their encrypted URLs, but keep network admission closed
  # until endpoint registration and the private pilot checks are complete.
  ainigma.challengeWorkers = {
    enable = true;
    admissionEnabled = false;
    ingressSopsFile =
      if deploymentEnvironment == "staging"
      then ../secrets/workers/staging/worker/ainigma_ingress_staging_host01.yaml
      else ../secrets/workers/production/worker/ainigma_ingress_production_host01.yaml;
    sandboxWorkerSopsFile =
      if deploymentEnvironment == "staging"
      then ../secrets/workers/staging/worker/ainigma_instance_worker_staging_host01.yaml
      else ../secrets/workers/production/worker/ainigma_instance_worker_production_host01.yaml;
  };
}
