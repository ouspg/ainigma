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
