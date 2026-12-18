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
  inherit (config.ainigma.rangeDatabase) remote authOrigin;
  state = "/var/lib/ainigma-deployment";
  builder = "ainigma-range-build";
  deploy = "ainigma-range-deploy";
  github = "/etc/credstore.encrypted/ainigma-range-github";
  migrations = ../../../cyber-range/supabase/migrations;
  # Refuse unattended changes to the database contract or its hosting profile.
  databaseRevision = builtins.hashString "sha256" (
    builtins.toJSON {
      inherit remote;
      localPackage =
        if remote == null then
          builtins.unsafeDiscardStringContext (toString supabaseDockerPackage)
        else
          null;
      files = lib.mapAttrs (name: _: builtins.hashFile "sha256" (migrations + "/${name}")) (
        builtins.readDir migrations
      );
      roles = builtins.hashFile "sha256" ../../../cyber-range/supabase/roles.sql;
      vault = builtins.hashFile "sha256" ../../../supabase/vault_access.sql;
    }
  );
  controller = pkgs.runCommand "ainigma-range-deployment" { } ''
    mkdir "$out"
    cp ${../scripts/range_release.py} "$out/range_release.py"
    cp ${../scripts/range_deploy.py} "$out/range_deploy.py"
  '';
in
{
  options.ainigma.rangeDeployment.repository = lib.mkOption {
    type = lib.types.strMatching "[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+";
    default = "ouspg/ainigma";
    description = "GitHub repository with the protected range-release branch.";
  };

  config = {
    environment.etc."ainigma/range-database-revision".text = databaseRevision;
    systemd.tmpfiles.rules = [ "d ${state} 0755 root root -" ];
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
    systemd.timers.${deploy} = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitInactiveSec = "2min";
        RandomizedDelaySec = "15s";
      };
    };
    systemd.services.${deploy} = {
      description = "Verify and activate an approved Ainigma range release";
      after = [
        "network-online.target"
        "ainigma-range.target"
      ];
      wants = [ "network-online.target" ];
      unitConfig = {
        ConditionPathExists = [
          "/etc/ainigma-range.env"
          github
        ];
        AssertPathIsMountPoint = "/var/lib/ainigma";
      };
      # An in-progress test switch must reach its health check and commit or roll back.
      restartIfChanged = false;
      stopIfChanged = false;
      path = [
        config.nix.package
        pkgs.systemd
        pkgs.gitMinimal
        pkgs.openssh
        pkgs.curl
        pkgs.coreutils
      ];
      environment = {
        RANGE_REPOSITORY = cfg.repository;
        RANGE_AUTH_ORIGIN = authOrigin;
        RANGE_PROBE_HOST = if remote == null then "" else remote.host;
        RANGE_PROBE = if remote == null then "${rangePackages.range-probe}/bin/ainigma-range-probe" else "";
      };
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "130min";
        UMask = "0077";
        LimitCORE = 0;
        LoadCredentialEncrypted = [
          "github:${github}"
        ]
        ++ lib.optional (remote != null) "probe:/etc/credstore.encrypted/ainigma-range-probe";
        ExecStart = "${pkgs.python3}/bin/python3 -Esu ${controller}/range_deploy.py";
      };
    };
  };
}
