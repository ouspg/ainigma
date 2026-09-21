{ ... }:
{
  imports = [ ./challenge-worker-podman-pilot.nix ];

  # Local Compose publishes Nginx on 31337 and forwards through the Docker host
  # gateway to this native ingress listener.
  ainigma.challengeWorkers = {
    publicHost = "challenge.local.test";
    ingressListenPort = 31338;
  };

  networking.hosts."127.0.0.1" = [ "challenge.local.test" ];
}
