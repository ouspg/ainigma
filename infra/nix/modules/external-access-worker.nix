{
  config,
  lib,
  pkgs,
  externalAccessWorkerPackageSet,
  ...
}:
let
  cfg = config.ainigma.externalAccessWorker;
in
{
  options.ainigma.externalAccessWorker = {
    enable = lib.mkEnableOption "the Ainigma external access worker";

    package = lib.mkOption {
      type = lib.types.package;
      default = externalAccessWorkerPackageSet.package;
      description = "The external access worker package to execute.";
    };

    entrypoint = lib.mkOption {
      type = lib.types.package;
      default = externalAccessWorkerPackageSet.entrypointFor cfg.package;
      description = "The SOPS-aware worker entrypoint.";
    };

    sopsFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        SOPS YAML file whose top-level scalar values are exported to the
        worker. Every worker host must select its own environment-specific file.
      '';
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "ainigma-external-access-worker";
      description = "System user running the worker.";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "ainigma-external-access-worker";
      description = "System group running the worker.";
    };

    intervalSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Delay between polling passes in watch mode.";
    };

    fullSweepSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "Delay between complete provider reconciliation sweeps.";
    };

    logLevel = lib.mkOption {
      type = lib.types.str;
      default = "info";
      description = "RUST_LOG filter for the worker.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${cfg.group} = {};

    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
    };

    systemd.services.ainigma-external-access-worker = {
      description = "Ainigma external access worker";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "supabase.service"
      ];
      requires = [ "supabase.service" ];
      wants = [ "network-online.target" ];

      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${cfg.entrypoint}/bin/ainigma-external-access-worker-entrypoint"
          "poll"
          "--watch"
          "--interval-seconds"
          (toString cfg.intervalSeconds)
          "--full-sweep-seconds"
          (toString cfg.fullSweepSeconds)
        ];
        Environment = [
          "SOPS_SECRETS_FILE=${cfg.sopsFile}"
          "SOPS_AGE_SSH_PRIVATE_KEY_FILE=/etc/ssh/ssh_host_ed25519_key"
          "SOPS_EXEC_USER=${cfg.user}"
          "RUST_LOG=${cfg.logLevel}"
          "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        ];
        # SOPS must read the root-owned SSH host key, then drops privileges
        # before execing the worker through SOPS_EXEC_USER.
        User = "root";
        Restart = "on-failure";
        RestartSec = "15s";
        TimeoutStopSec = "30s";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        UMask = "0077";
      };
    };
  };
}
