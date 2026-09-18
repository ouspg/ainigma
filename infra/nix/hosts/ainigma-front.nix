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
    supabaseUpstream = "${deployment.dataPrivateIpv4}:8000";
    workerIngressUpstream = "${deployment.workerPrivateIpv4}:31337";
  };
}
