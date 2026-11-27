{
  description = "Ainigma local OrbStack worker host";

  # The deployment script overrides this with the mounted repository path.
  inputs.ainigma.url = "path:/mnt/mac";

  outputs = {ainigma, ...}: let
    mkWorker = system:
      ainigma.inputs.nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./orbstack/configuration.nix
          ainigma.nixosModules.challenge-worker-podman-local
          {
            networking.firewall.enable = true;
            ainigma.challengeWorkers = {
              enable = true;
              admissionEnabled = true;
              ingressEnvironmentFile = "/var/lib/ainigma-local-worker/ingress.env";
              sandboxWorkerEnvironmentFile = "/var/lib/ainigma-local-worker/sandbox.env";
            };
            systemd.services.ainigma-ingress-worker.unitConfig.ConditionPathExists = "/var/lib/ainigma-local-worker/ingress.env";
            systemd.services.ainigma-sandbox-worker.unitConfig.ConditionPathExists = "/var/lib/ainigma-local-worker/sandbox.env";
          }
        ];
      };
  in {
    nixosConfigurations = {
      ainigma-local-worker-aarch64 = mkWorker "aarch64-linux";
      ainigma-local-worker-x86_64 = mkWorker "x86_64-linux";
    };
  };
}
