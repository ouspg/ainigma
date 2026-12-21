{
  config,
  lib,
  pkgs,
  artifactBuilderPackage ? null,
  ...
}:
let
  cfg = config.ainigma.artifactBuilder;
  usesSops = cfg.sopsFile != null;
  sandbox = config.systemd.services.ainigma-sandbox-worker;
  # Rootless Podman re-executes every invocation for this user into the
  # per-user pause-process namespaces, which are created once by whichever unit
  # calls podman first. In this deployment that is the sandbox worker, so this
  # unit's own mount namespace (PrivateTmp, ReadWritePaths, BindReadOnlyPaths)
  # is invisible to podman and its children. Every path podman reads or writes
  # must exist in the sandbox worker's namespace: the shared state directory
  # below, its runtime directory, the shared image store, or the read-only Nix
  # store.
  workerHome = sandbox.environment.HOME;
  podmanTmpDirectory = "${workerHome}/podman-tmp";
  # podman build writes --iidfile inside the per-lease output directory.
  buildDirectory = "${workerHome}/artifact-builder";
  # Storage can be replaced after boot. Prepare only these children as the
  # worker, without privileged ownership changes under its writable home.
  prepareDirectory = path: [
    "${pkgs.coreutils}/bin/test ! -L ${path}"
    "${pkgs.coreutils}/bin/install -d -m 0700 -g ainigma-challenge ${path}"
  ];
  builderPath = lib.makeBinPath [
    pkgs.podman
    pkgs.crun
    pkgs.coreutils
    pkgs.findutils
    pkgs.gitMinimal
    pkgs.gnugrep
    pkgs.gnused
    pkgs.gnutar
    pkgs.jq
    pkgs.nix
    pkgs.systemd
  ];
in
{
  options.ainigma.artifactBuilder = {
    enable = lib.mkEnableOption "the colocated Ainigma task artifact builder";
    enableStorage = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Give the builder a private Storage upload token for download outputs. Disable for instance-only tracks.";
    };
    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = artifactBuilderPackage;
      description = "Nix-built artifact builder executable.";
    };
    contract = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to a single track TOML. Set null to discover range tracks under source.";
    };
    source = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Source root for build directories. Range mode reads current and published Git revisions from a local checkout, or loads */challenge.toml from an immutable source tree.";
    };
    sopsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Host-recipient SOPS file with builder database, Storage, and verifier credentials.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime systemd EnvironmentFile supplied instead of a SOPS file.";
    };
  };

  config = lib.mkIf cfg.enable {
    nix.settings.extra-platforms = [ "i686-linux" ];

    assertions = [
      {
        assertion =
          config.ainigma.challengeWorkers.enable && config.ainigma.challengeWorkers.runtime == "podman";
        message = "ainigma.artifactBuilder requires the colocated Podman sandbox worker";
      }
      {
        assertion = cfg.package != null && cfg.source != null;
        message = "ainigma.artifactBuilder requires a package and build source";
      }
      {
        assertion = usesSops != (cfg.environmentFile != null);
        message = "Set exactly one of ainigma.artifactBuilder.sopsFile and environmentFile";
      }
    ];

    sops.secrets = lib.mkIf usesSops (
      lib.mapAttrs'
        (
          name: key:
          lib.nameValuePair "ainigma-artifact-builder-${name}" {
            sopsFile = cfg.sopsFile;
            inherit key;
            owner = "ainigma-sandbox-worker";
            group = "ainigma-challenge";
            mode = "0400";
          }
        )
        (
          {
            database-url = "DATABASE_URL";
            flag-salt = "FLAG_SALT";
            pepper-key-id = "PEPPER_KEY_ID";
          }
          // lib.optionalAttrs cfg.enableStorage {
            supabase-url = "SUPABASE_URL";
            publishable-key = "SUPABASE_PUBLISHABLE_KEY";
            storage-token = "AINIGMA_ARTIFACT_STORAGE_TOKEN";
          }
        )
    );

    sops.templates."ainigma-artifact-builder.env" = lib.mkIf usesSops {
      owner = "ainigma-sandbox-worker";
      group = "ainigma-challenge";
      mode = "0400";
      content = ''
        DATABASE_URL=${config.sops.placeholder.ainigma-artifact-builder-database-url}
        FLAG_SALT=${config.sops.placeholder.ainigma-artifact-builder-flag-salt}
        PEPPER_KEY_ID=${config.sops.placeholder.ainigma-artifact-builder-pepper-key-id}
      ''
      + lib.optionalString cfg.enableStorage ''
        SUPABASE_URL=${config.sops.placeholder.ainigma-artifact-builder-supabase-url}
        SUPABASE_PUBLISHABLE_KEY=${config.sops.placeholder.ainigma-artifact-builder-publishable-key}
        AINIGMA_ARTIFACT_STORAGE_TOKEN=${config.sops.placeholder.ainigma-artifact-builder-storage-token}
      '';
      restartUnits = [ "ainigma-artifact-builder.service" ];
    };

    # Pruning takes an exclusive flock on the same directory as build jobs.
    systemd.services.ainigma-podman-prune = {
      environment.WORKDIR = buildDirectory;
      serviceConfig.ExecStartPre = prepareDirectory buildDirectory;
    };
    systemd.services.ainigma-artifact-builder = {
      description = "Ainigma task artifact builder";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "ainigma-sandbox-worker.service"
      ]
      ++ lib.optional usesSops "sops-install-secrets.service";
      after = [
        "network-online.target"
        "ainigma-sandbox-worker.service"
      ]
      ++ lib.optional usesSops "sops-install-secrets.service";
      wants = [ "network-online.target" ];
      environment = {
        # A Nix source path stays in the store, where podman can see it.
        # Range directory mode can instead read a local Git checkout.
        AINIGMA_CHALLENGE_ROOT = lib.mkIf (cfg.contract == null) "${cfg.source}";
        AINIGMA_PROJECT_ROOT = lib.mkIf (cfg.contract != null) "${cfg.source}";
        AINIGMA_TRACK_CONTRACT = lib.mkIf (cfg.contract != null) "${cfg.contract}";
        # Podman's own temporary area. Its default /var/tmp is this unit's
        # private tmpfs, which podman cannot see.
        TMPDIR = podmanTmpDirectory;
        WORKDIR = buildDirectory;
        HOME = workerHome;
        inherit (sandbox.environment) XDG_RUNTIME_DIR CONTAINERS_CONF CONTAINERS_STORAGE_CONF;
        PATH = lib.mkForce "/run/wrappers/bin:${builderPath}";
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        RUST_LOG = "info";
      };
      serviceConfig = {
        ExecStartPre = prepareDirectory buildDirectory ++ prepareDirectory podmanTmpDirectory;
        ExecStart = "${cfg.package}/bin/ainigma-artifact-builder";
        EnvironmentFile =
          if usesSops then config.sops.templates."ainigma-artifact-builder.env".path else cfg.environmentFile;
        User = "ainigma-sandbox-worker";
        Group = "ainigma-challenge";
        ReadWritePaths = [
          workerHome
          sandbox.environment.XDG_RUNTIME_DIR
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
        # Podman runs in the sandbox worker's namespace; see the note on
        # ProtectKernelTunables in challenge-workers.nix.
        ProtectKernelTunables = false;
        UMask = "0077";
      };
    };
  };
}
