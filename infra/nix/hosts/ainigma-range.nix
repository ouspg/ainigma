{
  config,
  lib,
  rangePackages,
  ...
}:
let
  state = "/var/lib/ainigma";
  workerState = "/var/lib/ainigma-sandbox-worker";
  # Public configuration, installed only after migrations and registration.
  site = "/etc/ainigma-range.env";
  # Reserve both HTTP upstreams to privileged binders, including during restarts.
  apiListen = "127.0.0.1:880";
  credentials = "/run/ainigma-range-credentials";
  consumers = [
    "ainigma-range-api"
    "ainigma-ingress-worker"
    "ainigma-sandbox-worker"
    "ainigma-artifact-builder"
  ];
  credentialUnit = "ainigma-range-credentials.service";
  target = "ainigma-range.target";
  privateService = {
    DynamicUser = true;
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectProc = "invisible";
    ProtectHome = true;
    LimitCORE = 0;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    Restart = "on-failure";
    RestartSec = "5s";
  };
in
{
  imports = [
    ../modules/range-database.nix
    ../modules/range-deployment.nix
    ../modules/challenge-workers.nix
    ../modules/artifact-builder.nix
    ../modules/range-credentials.nix
  ];

  networking.hostName = "ainigma-range";
  image.baseName = lib.mkForce "ainigma-range";
  networking.firewall.allowedTCPPorts = [
    22
    443
  ];

  # Attach an encrypted, preformatted Cinder volume. Never initialize a device
  # implicitly or fall back to the root filesystem for production state.
  fileSystems."${state}" = {
    device = "/dev/disk/by-label/ainigma-range";
    fsType = "ext4";
    options = [
      "nofail"
      "x-systemd.device-timeout=30s"
    ];
  };
  fileSystems."${workerState}" = {
    device = "${state}/worker";
    fsType = "none";
    options = [
      "bind"
      "nofail"
      "x-systemd.requires-mounts-for=${state}"
    ];
  };
  ainigma.challengeWorkers = {
    enable = true;
    admissionEnabled = true;
    publicHost = "challenge.local.test";
    ingressListenAddress = "127.0.0.1";
    ingressListenPort = 31338;
    ingressOpenFirewall = false;
    guestPort = 8080;
    ingressEnvironmentFile = "${credentials}/ingress.env";
    sandboxWorkerEnvironmentFile = "${credentials}/sandbox.env";
  };
  ainigma.artifactBuilder = {
    enable = true;
    enableStorage = false;
    source = "${state}/challenges";
    environmentFile = "${credentials}/builder.env";
  };

  # An unprovisioned Glance image boots to SSH only. The site file is the final
  # activation step. Registration and migrations are never boot-time operations.
  systemd.paths.ainigma-range = {
    wantedBy = [ "multi-user.target" ];
    pathConfig = {
      PathExists = site;
      Unit = target;
    };
  };
  systemd.targets.ainigma-range = {
    description = "Ainigma range services";
    wants = map (name: "${name}.service") (
      consumers
      ++ [
        "caddy"
        "ainigma-range-gateway"
      ]
    );
  };
  systemd.services = lib.mkMerge [
    {
      podman-restart.enable = false;
      ainigma-podman-prune = {
        unitConfig.ConditionPathIsMountPoint = workerState;
        serviceConfig.ProtectProc = "invisible";
      };
      # A remote database can be healthy while local challenge state is missing.
      ainigma-range-credentials.unitConfig = {
        RequiresMountsFor = [ state ];
        AssertPathIsMountPoint = state;
      };
      ainigma-sandbox-worker.unitConfig = {
        RequiresMountsFor = [ workerState ];
        AssertPathIsMountPoint = workerState;
      };
    }
    (lib.genAttrs consumers (_: {
      wantedBy = lib.mkForce [ ];
      after = [ credentialUnit ];
      requires = [ credentialUnit ];
      partOf = [
        target
        credentialUnit
      ];
      serviceConfig.LimitCORE = 0;
      serviceConfig.ProtectProc = "invisible";
    }))
    {
      ainigma-range-api = {
        description = "Range operator console and API";
        environment = {
          RANGE_LISTEN = apiListen;
          RANGE_SUPABASE_URL = config.ainigma.rangeDatabase.authOrigin;
          RANGE_UI_DIR = "${rangePackages.range-web}";
        };
        serviceConfig = privateService // {
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          ExecStart = "${rangePackages.range-api}/bin/ainigma-range-api";
          EnvironmentFile = [
            site
            "${credentials}/api.env"
          ];
        };
        preStart = ''
          [[ "$RANGE_ORIGIN" =~ ^https://[a-z0-9.-]+$ && -n "$RANGE_CATALOG_OWNER" ]]
          [[ "$RANGE_SUPABASE_URL" == ${lib.escapeShellArg config.ainigma.rangeDatabase.authOrigin} ]]
        '';
      };
      ainigma-range-gateway = {
        description = "Private range TLS endpoint";
        partOf = [ target ];
        after = [ "ainigma-ingress-worker.service" ];
        # A private wildcard certificate is needed only for HTTPS targets.
        unitConfig.ConditionPathExists = "/etc/credstore.encrypted/ainigma-gateway";
        serviceConfig = privateService // {
          LoadCredentialEncrypted = "gateway.key:/etc/credstore.encrypted/ainigma-gateway";
          Environment = [
            "RANGE_GATEWAY_CERT=/etc/ainigma-gateway.crt"
            "RANGE_GATEWAY_KEY=%d/gateway.key"
          ];
          ExecStart = "${rangePackages.range-gateway}/bin/ainigma-range-gateway";
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
        };
      };
      caddy = {
        wantedBy = lib.mkForce [ ];
        partOf = [
          target
          credentialUnit
        ];
        requires = [ credentialUnit ];
        after = [
          "ainigma-range-api.service"
          credentialUnit
        ];
        serviceConfig.ProtectProc = "invisible";
        preStart = ''
          [[ "$RANGE_ORIGIN" =~ ^https://[a-z0-9.-]+$ ]]
        '';
      };
    }
  ];
  services.caddy = {
    enable = true;
    enableReload = false;
    environmentFile = site;
    globalConfig = ''
      admin off
      auto_https disable_redirects
    '';
    extraConfig = ''
      {$RANGE_ORIGIN} {
        respond /v1/runner/* 404
        reverse_proxy ${apiListen}
      }
    '';
  };
}
