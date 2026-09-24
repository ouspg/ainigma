{
  config,
  lib,
  pkgs,
  artifactBuilderPackage ? null,
  artifactBuilderSource ? null,
  ...
}:
let
  cfg = config.ainigma.artifactBuilder;
  sandbox = config.systemd.services.ainigma-sandbox-worker;
  podmanPath = lib.makeBinPath [
    pkgs.podman
    pkgs.crun
    pkgs.coreutils
    pkgs.findutils
    pkgs.gnugrep
    pkgs.gnused
    pkgs.clang
    pkgs.systemd
  ];
in
{
  options.ainigma.artifactBuilder = {
    enable = lib.mkEnableOption "the colocated Ainigma assignment artifact builder";
    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = artifactBuilderPackage;
      description = "Nix-built artifact builder executable.";
    };
    source = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = artifactBuilderSource;
      description = "Immutable assignment contract and build files.";
    };
    sopsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Host-recipient SOPS file with builder database, Storage, and verifier credentials.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.ainigma.challengeWorkers.enable
          && config.ainigma.challengeWorkers.runtime == "podman";
        message = "ainigma.artifactBuilder requires the colocated Podman sandbox worker";
      }
      {
        assertion = cfg.package != null && cfg.source != null && cfg.sopsFile != null;
        message = "ainigma.artifactBuilder requires a package, immutable source, and SOPS file";
      }
    ];

    sops.secrets = lib.mapAttrs' (name: key: lib.nameValuePair "ainigma-artifact-builder-${name}" {
      sopsFile = cfg.sopsFile;
      inherit key;
      owner = "ainigma-sandbox-worker";
      group = "ainigma-challenge";
      mode = "0400";
    }) {
      database-url = "DATABASE_URL";
      supabase-url = "SUPABASE_URL";
      publishable-key = "SUPABASE_PUBLISHABLE_KEY";
      storage-token = "AINIGMA_ARTIFACT_STORAGE_TOKEN";
      flag-salt = "FLAG_SALT";
      pepper-key-id = "PEPPER_KEY_ID";
    };

    sops.templates."ainigma-artifact-builder.env" = {
      owner = "ainigma-sandbox-worker";
      group = "ainigma-challenge";
      mode = "0400";
      content = ''
        DATABASE_URL=${config.sops.placeholder.ainigma-artifact-builder-database-url}
        SUPABASE_URL=${config.sops.placeholder.ainigma-artifact-builder-supabase-url}
        SUPABASE_PUBLISHABLE_KEY=${config.sops.placeholder.ainigma-artifact-builder-publishable-key}
        AINIGMA_ARTIFACT_STORAGE_TOKEN=${config.sops.placeholder.ainigma-artifact-builder-storage-token}
        FLAG_SALT=${config.sops.placeholder.ainigma-artifact-builder-flag-salt}
        PEPPER_KEY_ID=${config.sops.placeholder.ainigma-artifact-builder-pepper-key-id}
      '';
      restartUnits = [ "ainigma-artifact-builder.service" ];
    };

    systemd.services.ainigma-artifact-builder = {
      description = "Ainigma assignment artifact builder";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "ainigma-sandbox-worker.service"
        "sops-install-secrets.service"
      ];
      after = [
        "network-online.target"
        "ainigma-sandbox-worker.service"
        "sops-install-secrets.service"
      ];
      wants = [ "network-online.target" ];
      environment = {
        AINIGMA_PROJECT_ROOT = "/srv/ainigma-source";
        WORKDIR = "/var/lib/ainigma-artifact-builder";
        HOME = sandbox.environment.HOME;
        XDG_RUNTIME_DIR = sandbox.environment.XDG_RUNTIME_DIR;
        CONTAINERS_CONF = sandbox.environment.CONTAINERS_CONF;
        PATH = lib.mkForce "/run/wrappers/bin:${podmanPath}";
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        RUST_LOG = "info";
      };
      serviceConfig = {
        ExecStart = "${cfg.package}/bin/ainigma-artifact-builder";
        EnvironmentFile = config.sops.templates."ainigma-artifact-builder.env".path;
        User = "ainigma-sandbox-worker";
        Group = "ainigma-challenge";
        StateDirectory = "ainigma-artifact-builder";
        StateDirectoryMode = "0700";
        BindReadOnlyPaths = [ "${cfg.source}:/srv/ainigma-source" ];
        ReadWritePaths = [
          "/var/lib/ainigma-artifact-builder"
          "/var/lib/ainigma-sandbox-worker"
          "/run/ainigma-sandbox-worker"
        ];
        Delegate = true;
        Restart = "on-failure";
        RestartSec = "15s";
        TimeoutStopSec = "45s";
        LimitNOFILE = 16384;
        NoNewPrivileges = false;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictRealtime = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        UMask = "0077";
      };
    };
  };
}
