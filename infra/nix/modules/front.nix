{
  config,
  lib,
  pkgs,
  pins,
  ...
}:
let
  cfg = config.ainigma.front;
  web = import ../packages/web.nix {
    inherit pkgs;
    inherit (pins.web) version nodejs npmVersion npmHash npmDepsHash;
    src = ../../..;
    publicAuthMode = "github";
    publicFeatureFinnish = "false";
    publicSupabaseUrl = "https://${cfg.apiDomain}";
    publicSupabasePublishableKey = cfg.publicSupabasePublishableKey;
  };

in
{
  imports = [ ./front-nginx.nix ];

  options.ainigma.front = {
    enable = lib.mkEnableOption "the Ainigma front host";

    siteDomain = lib.mkOption {
      type = lib.types.str;
      default = "staging.ainigma.ouspg.org";
      description = "Hostname serving the Astro application.";
    };

    apiDomain = lib.mkOption {
      type = lib.types.str;
      default = "api.staging.ainigma.ouspg.org";
      description = "Hostname serving the Supabase API gateway.";
    };

    challengeDomain = lib.mkOption {
      type = lib.types.str;
      default = "challenge.staging.ainigma.ouspg.org";
      description = "DNS name used for the public learner TCP endpoint.";
    };

    challengeIngressEnabled = lib.mkEnableOption "the public challenge TCP ingress";

    acmeEmail = lib.mkOption {
      type = lib.types.str;
      description = "Email address used for the ACME account.";
    };

    publicSupabasePublishableKey = lib.mkOption {
      type = lib.types.str;
      description = ''
        The Supabase publishable key embedded in the public Astro bundle.
        This is intentionally public, but must be the key for the staging
        Supabase project before the image is deployed.
      '';
    };

    supabaseUpstream = lib.mkOption {
      type = lib.types.str;
      description = "Private data-host address and port for the Supabase API gateway.";
    };

    workerIngressUpstream = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Private worker-ingress address and port for the TCP stream.";
    };

    stagingBasicAuthFile = lib.mkOption {
      type = lib.types.str;
      description = ''
        Runtime htpasswd file installed for Nginx without entering the Nix
        store. Every enabled front host must select its own SOPS secret path.
      '';
    };

    webPort = lib.mkOption {
      type = lib.types.port;
      default = 4323;
      description = "Loopback port used by the Astro Node server.";
    };

    challengePort = lib.mkOption {
      type = lib.types.port;
      default = 31337;
      description = "Public TCP port for the challenge ingress.";
    };

    challengeMaxConnectionsPerIp = lib.mkOption {
      type = lib.types.ints.positive;
      default = 64;
      description = "Outer Nginx connection limit per source IP for challenge TCP.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.acmeEmail != "";
        message = "ainigma.front.acmeEmail must not be empty";
      }
      {
        assertion = cfg.publicSupabasePublishableKey != "";
        message = "ainigma.front.publicSupabasePublishableKey must not be empty";
      }
      {
        assertion = cfg.supabaseUpstream != "";
        message = "ainigma.front.supabaseUpstream must not be empty";
      }
      {
        assertion = !cfg.challengeIngressEnabled || cfg.workerIngressUpstream != "";
        message = "ainigma.front.workerIngressUpstream must not be empty";
      }
    ];

    security.acme = {
      acceptTerms = true;
      defaults.email = cfg.acmeEmail;
    };

    systemd.services.ainigma-web = {
      description = "Ainigma Astro web application";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        HOST = "127.0.0.1";
        NODE_ENV = "production";
        PORT = toString cfg.webPort;
        AINIGMA_COURSE_ASSET_ROOT = "${web.source}/courses";
      };
      serviceConfig = {
        ExecStart = "${pkgs.nodejs_24}/bin/node ${web.package}/apps/web/dist/server/entry.mjs";
        WorkingDirectory = "/";
        Restart = "on-failure";
        RestartSec = "5s";
        DynamicUser = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        UMask = "0077";
      };
    };
  };
}
