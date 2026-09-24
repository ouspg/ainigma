{
  config,
  lib,
  deploymentEnvironment ? "staging",
  ...
}:
let
  environment = deploymentEnvironment;
  isStaging = environment == "staging";
  deployment = import ../deployment.nix environment;
  publicSettings = import ../supabase-public.nix environment;
in {
  imports = [
    ../modules/base.nix
    ../modules/front.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-front";

  sops = lib.optionalAttrs isStaging {
    defaultSopsFile = ../secrets/front/staging.yaml;
    secrets.front-basic-auth = {
      key = "BASIC_AUTH_HTPASSWD";
      owner = "root";
      group = "nginx";
      mode = "0440";
      reloadUnits = ["nginx.service"];
    };
  };

  ainigma.front = {
    enable = true;

    inherit (publicSettings) acmeEmail;

    siteDomain =
      if isStaging
      then "staging.ainigma.ouspg.org"
      else "ainigma.ouspg.org";
    apiDomain =
      if isStaging
      then "api.staging.ainigma.ouspg.org"
      else "api.ainigma.ouspg.org";
    basicAuthFile =
      if isStaging
      then config.sops.secrets.front-basic-auth.path
      else null;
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
