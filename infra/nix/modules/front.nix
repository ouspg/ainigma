{
  config,
  lib,
  webPackage ? null,
  ...
}: let
  cfg = config.ainigma.front;
in {
  imports = [./front-nginx.nix];

  options.ainigma.front = {
    acmeEmail = lib.mkOption {
      type = lib.types.str;
      description = "Email address used for the ACME account.";
    };

    webPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = webPackage;
      description = "Self-contained Ainigma web server package.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.acmeEmail != "";
        message = "ainigma.front.acmeEmail must not be empty";
      }
      {
        assertion = cfg.webPackage != null;
        message = "ainigma.front.webPackage is required";
      }
    ];

    security.acme = {
      acceptTerms = true;
      defaults.email = cfg.acmeEmail;
    };

    systemd.services.ainigma-web = {
      description = "Ainigma Astro web application";
      wantedBy = ["multi-user.target"];
      wants = ["network-online.target"];
      after = ["network-online.target"];
      environment = {
        HOST = "127.0.0.1";
        NODE_ENV = "production";
        PORT = toString cfg.webPort;
        SUPABASE_INTERNAL_URL = "http://${cfg.supabaseHost}:${toString cfg.supabasePort}";
      };
      serviceConfig = {
        ExecStart = "${cfg.webPackage}/bin/ainigma-web";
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
