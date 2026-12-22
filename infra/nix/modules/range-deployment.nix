{
  config,
  lib,
  pkgs,
  supabaseDockerPackage,
  rangePackages,
  ...
}:
let
  cfg = config.ainigma.rangeDeployment;
  source = config.ainigma.artifactBuilder.source;
  inherit (config.ainigma.rangeDatabase) remote authOrigin;
  state = "/var/lib/ainigma-deployment";
  public = "${state}/public";
  builder = "ainigma-range-build";
  deploy = "ainigma-range-deploy";
  challenges = "ainigma-challenges-deploy";
  catalogReaders = "ainigma-catalog";
  cacheEnabled = cfg.cachePublicKey != null;
  github =
    if cacheEnabled then
      "/etc/credstore.encrypted/ainigma-range-release-download-github"
    else if cfg.repository != "ouspg/ainigma" then
      "/etc/credstore.encrypted/ainigma-range-github"
    else
      null;
  challengeCredential = "/etc/credstore.encrypted/ainigma-challenges-github";
  repositoryType = lib.types.strMatching "[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+";
  migrations = ../../../cyber-range/supabase/migrations;
  # Keep the existing revision stable when only the controller changes.
  host = {
    inherit remote;
    localPackage =
      if remote == null then
        builtins.unsafeDiscardStringContext (toString supabaseDockerPackage)
      else
        null;
    roles = builtins.hashFile "sha256" ../../../cyber-range/supabase/roles.sql;
    vault = builtins.hashFile "sha256" ../../../supabase/vault_access.sql;
  };
  files = lib.mapAttrs (
    name: type:
    assert type == "regular";
    builtins.hashFile "sha256" (migrations + "/${name}")
  ) (builtins.readDir migrations);
  digest = value: builtins.hashString "sha256" (builtins.toJSON value);
  controller = pkgs.runCommand "ainigma-range-deployment" { } ''
    mkdir "$out"
    cp ${../scripts/range_cache.py} "$out/range_cache.py"
    cp ${../scripts/range_release.py} "$out/range_release.py"
    cp ${../scripts/range_version.py} "$out/range_version.py"
    cp ${../scripts/range_deploy.py} "$out/range_deploy.py"
    cp ${../scripts/range_migrate.py} "$out/range_migrate.py"
    cp ${../scripts/range_challenges.py} "$out/range_challenges.py"
  '';
  timer = interval: {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitInactiveSec = interval;
      RandomizedDelaySec = "15s";
    };
  };
  # Both timers control the same admission marker. Skip a tick if the other
  # updater owns the lock, including throughout activation and crash recovery.
  deployment =
    {
      description,
      repository,
      credential,
      script,
      serviceConfig,
      extraPath ? [ ],
      extraEnvironment ? { },
    }:
    {
      inherit description;
      after = [
        "network-online.target"
        "ainigma-range.target"
      ];
      wants = [ "network-online.target" ];
      unitConfig = {
        ConditionPathExists = [
          "/etc/ainigma-range.env"
        ]
        ++ lib.optional (script == "range_deploy.py") "/etc/ainigma-range-auto-deploy"
        ++ lib.optional (credential != null) credential;
        AssertPathIsMountPoint = "/var/lib/ainigma";
      };
      restartIfChanged = false;
      stopIfChanged = false;
      path = [
        pkgs.systemd
        pkgs.gitMinimal
        pkgs.openssh
        pkgs.coreutils
      ]
      ++ extraPath;
      environment = {
        RANGE_REPOSITORY = repository;
        RANGE_AUTH_ORIGIN = authOrigin;
        RANGE_PROBE_HOST = if remote == null then "" else remote.host;
        RANGE_PROBE = if remote == null then "${rangePackages.range-probe}/bin/ainigma-range-probe" else "";
      }
      // extraEnvironment;
      serviceConfig = serviceConfig // {
        Type = "oneshot";
        LimitCORE = 0;
        LoadCredentialEncrypted =
          lib.optional (credential != null) "github:${credential}"
          ++ lib.optional (remote != null) "probe:/etc/credstore.encrypted/ainigma-range-probe";
        ExecStart = "${pkgs.util-linux}/bin/flock -n -E 0 ${state}/deploy.lock ${pkgs.python3}/bin/python3 -Esu ${controller}/${script}";
      };
    };
in
{
  options.ainigma.rangeDeployment.cachePublicKey = lib.mkOption {
    type = lib.types.nullOr (lib.types.strMatching "[a-zA-Z0-9._-]+:[a-zA-Z0-9+/]{43}=");
    default = null;
    description = "Require release artifacts signed by this Nix public key.";
  };
  options.ainigma.rangeDeployment.repository = lib.mkOption {
    type = repositoryType;
    default = "ouspg/ainigma";
    description = "GitHub repository with the protected range branch.";
  };
  options.ainigma.rangeDeployment.challengeRepository = lib.mkOption {
    type = repositoryType;
    default = "ouspg/ainigma-challenges";
    description = "Private GitHub repository with a protected main branch and challenge verification.";
  };

  config = {
    assertions = [
      {
        assertion = config.ainigma.challengeWorkers.minFreeGiB > 0;
        message = "Range deployments require positive minFreeGiB for system upgrades.";
      }
    ];
    # Keep the private Git store out of the group shared with ingress.
    users.groups.${catalogReaders} = { };
    systemd.services.ainigma-artifact-builder.serviceConfig.SupplementaryGroups = [ catalogReaders ];
    environment.systemPackages = [ pkgs.gitMinimal ];
    environment.etc."ainigma/range-database-revision".text = digest (host // { inherit files; });
    environment.etc."ainigma/range-database.json" = lib.mkIf (remote == null) {
      text = builtins.toJSON {
        host = digest host;
        inherit files;
      };
    };
    environment.etc."ainigma/range-migrations" = lib.mkIf (remote == null) { source = migrations; };
    environment.etc."ainigma/range-vault.sql" = lib.mkIf (remote == null) {
      source = ../../../supabase/vault_access.sql;
    };
    systemd.tmpfiles.rules = [
      "d ${state} 0755 root root -"
      "d ${public} 0755 root root -"
    ];
    systemd.services.caddy.environment.RANGE_VERSION_DIR = public;
    systemd.services.ainigma-range-api.environment.RANGE_MAINTENANCE_FILE = "${state}/maintenance";

    nix.settings = {
      sandbox = true;
      max-jobs = 1;
      cores = 2;
    };
    # Builds run under the daemon, outside the requesting client's cgroup.
    systemd.services.nix-daemon.serviceConfig = {
      CPUQuota = "200%";
      MemoryHigh = "6G";
      MemoryMax = "8G";
    };
    users.groups.${builder} = { };
    users.users.${builder} = {
      isSystemUser = true;
      group = builder;
      home = "/var/lib/${builder}";
    };
    systemd.services.${builder} = {
      description = "Build the approved range derivations in the Nix sandbox";
      serviceConfig = {
        User = builder;
        Type = "oneshot";
        StateDirectory = builder;
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/${builder}";
        EnvironmentFile = "${state}/build.env";
        ExecStart = "${config.nix.package}/bin/nix build --out-link candidate --no-write-lock-file \${SYSTEM_DRV}^out \${INPUTS_DRV}^out";
        TimeoutStartSec = "90min";
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        UMask = "0077";
      };
    };
    # A pending tip normally costs two API calls, plus one for ancestor discovery.
    systemd.timers.${deploy} = timer "4min";
    systemd.timers.${challenges} = timer "2min";
    systemd.services.${deploy} = deployment {
      description = "Verify and activate an approved Ainigma range release";
      repository = cfg.repository;
      credential = github;
      script = "range_deploy.py";
      extraEnvironment = {
        RANGE_CACHE_ENABLED = if cacheEnabled then "1" else "0";
        RANGE_CACHE_PUBLIC_KEY = if cacheEnabled then cfg.cachePublicKey else "";
        RANGE_ACP_READY_FILE = config.systemd.services.ainigma-range-api.environment.RANGE_ACP_READY_FILE;
        RANGE_MIN_FREE_GIB = toString config.ainigma.challengeWorkers.minFreeGiB;
      };
      extraPath = [
        config.nix.package
        pkgs.curl
      ]
      ++ lib.optionals (remote == null) [
        rangePackages.supabase-cli
        pkgs.postgresql_17.out
      ];
      serviceConfig = {
        TimeoutStartSec = "130min";
        RuntimeDirectory = deploy;
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
      };
    };
    systemd.services.${challenges} = deployment {
      description = "Refresh the verified Range challenge catalog";
      repository = cfg.challengeRepository;
      credential = challengeCredential;
      script = "range_challenges.py";
      extraEnvironment.RANGE_CHALLENGE_ROOT = source;
      serviceConfig = {
        TimeoutStartSec = "16min";
        # New objects and refs must be readable by the builder, never writable.
        Group = catalogReaders;
        UMask = "0027";
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [
          state
          "${source}/.git"
        ];
      };
    };
  };
}
