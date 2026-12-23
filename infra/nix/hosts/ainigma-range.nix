{
  config,
  lib,
  pkgs,
  rangePackages,
  ...
}:
let
  state = "/var/lib/ainigma";
  execution = builtins.fromJSON (
    builtins.readFile ../../../cyber-range/client/src/execution-policy.json
  );
  maxSandboxes = 8;
  sandboxStorageGiB = 1;
  sandboxOverlayGiB = 1;
  workerState = config.users.users.ainigma-sandbox-worker.home;
  graph = ".local/share/containers/storage";
  legacyStore = "${state}/worker/${graph}";
  localStore = "${workerState}/${graph}";
  durableMount = {
    RequiresMountsFor = [ state ];
    AssertPathIsMountPoint = state;
  };
  # Public configuration, installed only after migrations and registration.
  site = "/etc/ainigma-range.env";
  # Reserve plaintext hops to privileged binders, including during restarts.
  apiPort = "880";
  ingressPort = 883;
  apiListen = "127.0.0.1:${apiPort}";
  credentials = "/run/ainigma-range-credentials";
  apiEnvironment = [
    site
    "${credentials}/api.env"
    "${credentials}/runner.env"
  ];
  consumers = [
    "ainigma-range-api"
    "ainigma-range-gateway"
    "ainigma-range-runner"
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
    (import ../modules/range-runner.nix { inherit apiPort apiEnvironment credentials; })
  ];

  networking.hostName = "ainigma-range";
  image.baseName = lib.mkForce "ainigma-range";
  networking.firewall.allowedTCPPorts = [
    22
    443
  ];

  # Keep administrative access across switches without relying on instance metadata.
  users.users.cloud-user.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIxFXeFWXwa3U35QLoDEhC390BekkCoGlX306OSl/plX ainigma_prod"
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDX1s7Ki370eVWsXqpNG4HHqF17wj5Pyi9Vm/yAWVfM+Oz/4SHTvqvDq1FSRhIlu+UB8IGB1Ql2B61aCQ4SiM5HfUVO2LE+qu6/BcqCp/bseTam/FpILBADNg1cMS/TNZsWC0KDWl1x49xr7yZ8Mgrp+Q0aP0Y0l7mhkw5BqkExbt5EBtFADNAZhzB6yBD+edUYIGfHDRkNSseVRztaHkCl4LPbx1yryH2PBfKIpJkcstslAUP1Xq10eoQ/J+X5qRU6j4jU0wrDG5tisv2cHPkn/ybV6lQCZ1W3SAAW+HbV8eNRKWZVc/XfW68+cTdQfF2khIV53FF+t/01k6P07tUZ JariJ@DESKTOP-BNOQ027"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINweBTkPVMIdJCYYZIvIG7Q+GJTH/jwKSMq0Y5WKUDXo claude@Jaris-MacBook-Pro.local"
  ];

  # Attach an encrypted, preformatted Cinder volume. Never initialize a device
  # implicitly or fall back to the root filesystem for production state.
  fileSystems."${state}" = {
    device = "/dev/disk/by-label/ainigma-range";
    fsType = "ext4";
    options = [
      "nofail"
      "x-systemd.device-timeout=45s"
    ];
  };
  # Never let an automatic switch unmount a live store or start with an
  # empty home in its place. Migrate offline first (infra/nix/README.md).
  system.preSwitchChecks.range-worker-storage = ''
    if ${pkgs.util-linux}/bin/mountpoint -q ${workerState} ||
       [[ -d ${legacyStore} && ! -d ${localStore} ]]; then
      echo "Move the Range worker store to the encrypted system disk before switching." >&2
      exit 1
    fi
  '';
  ainigma.challengeWorkers = {
    enable = true;
    podmanCacheRetentionHours = 168;
    minFreeGiB = 15;
    inherit maxSandboxes sandboxStorageGiB sandboxOverlayGiB;
    sandboxCpus = execution.sandbox_cpus;
    sandboxMemoryMiB = execution.sandbox_memory_mib;
    totalSandboxCpus = maxSandboxes * execution.sandbox_cpus;
    totalSandboxMemoryMiB = maxSandboxes * execution.sandbox_memory_mib;
    totalSandboxStorageGiB = maxSandboxes * (sandboxStorageGiB + sandboxOverlayGiB);
    admissionEnabled = true;
    publicHost = "challenge.local.test";
    ingressListenAddress = "127.0.0.1";
    ingressListenPort = ingressPort;
    ingressOpenFirewall = false;
    guestPort = 8080;
    ingressEnvironmentFile = "${credentials}/ingress.env";
    sandboxWorkerEnvironmentFile = "${credentials}/sandbox.env";
  };
  ainigma.rangeRunner.concurrency = lib.mkDefault maxSandboxes;
  ainigma.artifactBuilder = {
    enable = true;
    enableStorage = false;
    source = "${state}/challenges";
    environmentFile = "${credentials}/builder.env";
  };
  ainigma.rangeDeployment.cachePublicKey = lib.removeSuffix "\n" (
    builtins.readFile ../range-cache.pub
  );
  ainigma.rangeDeployment.challengeRepository = lib.mkDefault "Nicceboy/ainigma-challenges";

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
    wants = map (name: "${name}.service") (consumers ++ [ "caddy" ]);
  };
  systemd.services = lib.mkMerge [
    {
      # A provider-encrypted ext4 volume needs no guest unlock credential.
      ainigma-range-unlock = {
        description = "Unlock the Range data volume";
        requiredBy = [ "var-lib-ainigma.mount" ];
        before = [
          "var-lib-ainigma.mount"
          "umount.target"
        ];
        after = [ "systemd-udev-trigger.service" ];
        conflicts = [ "umount.target" ];
        restartIfChanged = false;
        stopIfChanged = false;
        unitConfig = {
          DefaultDependencies = false;
          ConditionPathExists = "/etc/credstore.encrypted/ainigma-range-volume";
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "30s";
          LimitCORE = 0;
          LoadCredentialEncrypted = "volume.key:/etc/credstore.encrypted/ainigma-range-volume";
          ExecStartPre = "${pkgs.systemd}/bin/udevadm wait --timeout=20 /dev/disk/by-label/ainigma-range-luks";
          ExecStart = "${pkgs.cryptsetup}/bin/cryptsetup open --type luks2 --key-file %d/volume.key /dev/disk/by-label/ainigma-range-luks ainigma-range";
          ExecStop = "${pkgs.cryptsetup}/bin/cryptsetup close ainigma-range";
        };
      };
      podman-restart.enable = false;
      ainigma-podman-prune = {
        unitConfig = {
          ConditionPathIsMountPoint = "!${workerState}";
          ConditionPathIsDirectory = workerState;
        };
        serviceConfig.ProtectProc = "invisible";
      };
      # A remote database can be healthy while local challenge state is missing.
      ainigma-range-credentials.unitConfig = durableMount;
      ainigma-artifact-builder.unitConfig = durableMount;
      # Rotate the host-local token and gateway trust together. Neither
      # belongs in the database export or the public site file.
      ainigma-range-credentials.path = [
        pkgs.openssl
        pkgs.systemd
      ];
      ainigma-range-credentials.serviceConfig.RestrictAddressFamilies = [ "AF_UNIX" ];
      ainigma-range-credentials.postStart = ''
        set -euo pipefail
        cd "$RUNTIME_DIRECTORY"
        token=$(openssl rand -hex 32)
        printf 'RANGE_RUNNER_TOKEN=%s\n' "$token" >runner.env
        chmod 0400 runner.env
        key=/etc/credstore.encrypted/ainigma-gateway
        if [[ -e "$key" || -e /etc/ainigma-gateway.crt || -e /etc/ainigma-gateway-ca.crt ]]; then
          # A partial existing deployment must never get replacement keys.
          systemd-creds decrypt --name=gateway.key "$key" gateway-key.pem
          cp /etc/ainigma-gateway.crt gateway-chain.pem
          if [[ -f /etc/ainigma-gateway-ca.crt ]]; then
            cp /etc/ainigma-gateway-ca.crt gateway-ca.pem
          else
            # Existing installations may include their private CA in the
            # serving chain. Never trust the leaf itself as an issuer.
            sed '1,/^-----END CERTIFICATE-----/d' gateway-chain.pem >gateway-ca.pem
            if [[ ! -s gateway-ca.pem ]]; then
              echo "Install the gateway issuer at /etc/ainigma-gateway-ca.crt" >&2
              exit 1
            fi
          fi
        else
          ${pkgs.bash}/bin/bash ${../scripts/range-gateway-tls.sh} "$RUNTIME_DIRECTORY" 3650
        fi
        openssl verify -purpose sslserver -verify_hostname probe.targets.test \
          -CAfile gateway-ca.pem -untrusted gateway-chain.pem gateway-chain.pem
      '';
      ainigma-ingress-worker.serviceConfig = {
        AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
        CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
      };
      ainigma-sandbox-worker.unitConfig = {
        AssertPathIsMountPoint = "!${workerState}";
        # A boot can bypass the switch check. Require the migrated store
        # whenever the old Cinder store is still present.
        AssertPathIsDirectory = [
          "|!${legacyStore}"
          "|${localStore}"
        ];
      };
      ainigma-sandbox-worker.serviceConfig.DelegateSubgroup = "worker";
      # Challenge entrypoints can also start build containers via Podman.
      ainigma-artifact-builder.serviceConfig.DelegateSubgroup = "builder";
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
          RANGE_RUNNER_SLOTS = toString config.ainigma.rangeRunner.concurrency;
          RANGE_CODEX_AVAILABLE = "0";
          # The browser reaches this privileged loopback socket over SSH.
          RANGE_CHATGPT_CALLBACK_PORT = "55411";
          RANGE_CHATGPT_CALLBACK_LISTEN_PORT = "882";
          RANGE_SUPABASE_URL = config.ainigma.rangeDatabase.authOrigin;
          RANGE_UI_DIR = "${rangePackages.range-web}";
        };
        serviceConfig = privateService // {
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          ExecStart = "${rangePackages.range-api}/bin/ainigma-range-api";
          EnvironmentFile = apiEnvironment;
        };
        preStart = ''
          [[ "$RANGE_ORIGIN" =~ ^https://[a-z0-9.-]+$ ]]
          [[ "$RANGE_LISTEN" == "${apiListen}" && "$RANGE_RUNNER_TOKEN" =~ ^[0-9a-f]{64}$ ]]
          [[ "$RANGE_SUPABASE_URL" == ${lib.escapeShellArg config.ainigma.rangeDatabase.authOrigin} ]]
        '';
      };
      ainigma-range-gateway = {
        description = "Private range TLS endpoint";
        after = [ "ainigma-ingress-worker.service" ];
        environment.RANGE_INGRESS_PORT = toString ingressPort;
        serviceConfig = privateService // {
          LoadCredential = [
            "gateway.key:${credentials}/gateway-key.pem"
            "gateway.crt:${credentials}/gateway-chain.pem"
          ];
          Environment = [
            "RANGE_GATEWAY_CERT=%d/gateway.crt"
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
        @version path_regexp ^/range-version[.]json$
        handle @version {
          header Cache-Control no-store
          @unsupported not method GET HEAD
          header @unsupported Allow "GET, HEAD"
          respond @unsupported 405
          file_server {
            root {$RANGE_VERSION_DIR}
          }
        }
        handle {
          respond /v1/runner/* 404
          reverse_proxy ${apiListen}
        }
      }
    '';
  };
}
