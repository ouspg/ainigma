{ config, ... }:
let
  environment = "staging";
  deployment = import ../deployment.nix environment;
  publicSettings = import ../supabase-public.nix environment;
in
{
  imports = [
    ../modules/base.nix
    ../modules/front.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-front";

  sops.defaultSopsFile = ../secrets/front/staging.yaml;
  sops.secrets.front-basic-auth = {
    key = "BASIC_AUTH_HTPASSWD";
    owner = "root";
    group = "nginx";
    mode = "0440";
    restartUnits = [ "nginx.service" ];
  };

  ainigma.front = {
    enable = true;

    inherit (publicSettings) acmeEmail publicSupabasePublishableKey;

    stagingBasicAuthFile = config.sops.secrets.front-basic-auth.path;
    supabaseHost = deployment.dataPrivateIpv4;
    # Enable only after schema/backfills, worker registrations, protected
    # sockets, and one offering have passed the rollout checks.
    challengeIngressEnabled = false;
    challengeIngressUpstreams = [
      {
        host = deployment.workerPrivateIpv4;
        port = 31337;
      }
    ];
  };
}
