{
  accessWorker,
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ainigma.externalAccessWorker;
  workerPackage = accessWorker.packages.${pkgs.system}.worker;
  workerLauncher = pkgs.writeShellApplication {
    name = "ainigma-external-access-worker-launcher";
    runtimeInputs = [ pkgs.ruby ];
    text = ''
      source_file="$1"
      shift
      exec ruby - "$source_file" "$@" <<'RUBY'
      require "yaml"

      source_path = ARGV.shift
      command = ARGV
      abort "worker source path and command are required" if source_path.nil? || command.empty?

      values = YAML.safe_load(
        File.read(source_path),
        permitted_classes: [],
        permitted_symbols: [],
        aliases: false
      )
      abort "worker SOPS source must contain a top-level mapping" unless values.is_a?(Hash)

      values.each do |key, value|
        next if key == "sops"

        unless key.is_a?(String) && key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
          abort "invalid environment variable name in worker SOPS source"
        end
        unless value.nil? || value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
          abort "worker SOPS source values must be scalar"
        end

        ENV[key] = value.nil? ? "" : value.to_s
      end

      exec(ENV.to_h, *command)
      RUBY
    '';
  };
in
{
  options.ainigma.externalAccessWorker = {
    enable = lib.mkEnableOption "the Ainigma external access worker";

    package = lib.mkOption {
      type = lib.types.package;
      default = workerPackage;
      description = "The external access worker package to execute.";
    };

    environmentSource = lib.mkOption {
      type = lib.types.str;
      default = "/run/secrets/ainigma-external-access-worker.yaml";
      description = ''
        Decrypted top-level YAML source supplied by sops-nix. All scalar values
        are exported to the worker process at startup.
      '';
    };

    sopsFile = lib.mkOption {
      type = lib.types.path;
      default = ../../github/access-worker/secrets/ainigma-test-worker.yaml;
      description = ''
        SOPS YAML file whose top-level scalar values are exported to the
        worker. Change this path to select another environment.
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
        "sops-install-secrets.service"
        "supabase.service"
      ];
      requires = [
        "sops-install-secrets.service"
        "supabase.service"
      ];
      wants = [ "network-online.target" ];

      unitConfig = {
        ConditionPathExists = cfg.environmentSource;
      };

      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${workerLauncher}/bin/ainigma-external-access-worker-launcher"
          (lib.escapeShellArg cfg.environmentSource)
          (lib.escapeShellArg "${cfg.package}/bin/ainigma-external-access-worker")
          "poll"
          "--watch"
          "--interval-seconds"
          (toString cfg.intervalSeconds)
          "--full-sweep-seconds"
          (toString cfg.fullSweepSeconds)
        ];
        Environment = [
          "RUST_LOG=${cfg.logLevel}"
          "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
        ];
        User = cfg.user;
        Group = cfg.group;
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
