{ ... }:
{
  imports = [
    ../modules/base.nix
    ../modules/challenge-workers.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-worker";

  # cPouta has no nested KVM, but it can run the temporary rootless-Podman
  # sandbox profile. Keep admission disabled until the dedicated worker
  # logins/SOPS files and endpoint registration are supplied by deployment.
  ainigma.challengeWorkers.enable = false;
  ainigma.challengeWorkers.admissionEnabled = false;
}
