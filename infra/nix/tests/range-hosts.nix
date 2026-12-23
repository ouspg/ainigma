# Evaluate the real Range and teaching worker host modules.
{
  hosts,
  pkgs,
  adminModule,
  probeModule,
  probePackage,
}:
let
  inherit (pkgs) lib;
  state = "/var/lib/ainigma";
  workerState = "/var/lib/ainigma-sandbox-worker";
  runnerState = "/var/lib/ainigma-range-runner";
  execution = builtins.fromJSON (
    builtins.readFile ../../../cyber-range/client/src/execution-policy.json
  );
  local = hosts.ainigma-range.config;
  workerStorage = local.systemd.services.ainigma-sandbox-worker.environment.CONTAINERS_STORAGE_CONF;
  storage = (builtins.fromTOML (builtins.unsafeDiscardStringContext workerStorage.text)).storage;
  usesWorkerStorage =
    config:
    let
      services = config.systemd.services;
      account = config.users.users.ainigma-sandbox-worker;
      requiredIds = config.ainigma.challengeWorkers.maxSandboxes * 65536;
      units = [
        services.ainigma-sandbox-worker
        services.ainigma-podman-prune
      ]
      ++ lib.optional config.ainigma.artifactBuilder.enable services.ainigma-artifact-builder;
    in
    builtins.all (unit: unit.environment.CONTAINERS_STORAGE_CONF == workerStorage) units
    && services.ainigma-podman-prune.unitConfig.Requisite == "ainigma-sandbox-worker.service"
    &&
      (lib.singleton {
        startUid = 200000;
        count = requiredIds;
      }) == account.subUidRanges
    &&
      (lib.singleton {
        startGid = 200000;
        count = requiredIds;
      }) == account.subGidRanges;
  database = {
    host = "db.range.example.org";
    authOrigin = "https://auth.range.example.org";
  };
  remote =
    (hosts.ainigma-range.extendModules {
      modules = [
        {
          ainigma.rangeDatabase.remote = database;
          ainigma.rangeRunner.concurrency = 1;
        }
      ];
    }).config;
  observer =
    (hosts.csc-pouta-image.extendModules {
      modules = [
        adminModule
        probeModule
        {
          ainigma.rangeDatabaseProbe = {
            package = probePackage;
            publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI" + lib.concatStrings (lib.replicate 43 "A");
          };
        }
      ];
    }).config;

  application =
    config:
    let
      services = config.systemd.services;
      api = services.ainigma-range-api.environment;
      runner = services.ainigma-range-runner;
      sandbox = services.ainigma-sandbox-worker;
      builder = services.ainigma-artifact-builder;
      prune = services.ainigma-podman-prune;
      prepares =
        unit: path:
        builtins.any (
          cmd: lib.hasInfix "/bin/install " cmd && lib.hasSuffix " ${path}" cmd
        ) unit.serviceConfig.ExecStartPre;
      credentials = services.ainigma-range-credentials;
      ingress = services.ainigma-ingress-worker;
      gateway = services.ainigma-range-gateway;
      catalog = services.ainigma-challenges-deploy;
      platform = services.ainigma-range-deploy;
      worker = config.ainigma.challengeWorkers;
      probeHost = config.ainigma.rangeDatabase.remote.host or "";
      buildUser = services.ainigma-range-build.serviceConfig.User;
      slots = toString config.ainigma.rangeRunner.concurrency;
    in
    # Only SSH and HTTPS are public. The private hops must agree at both ends.
    assert config.services.openssh.settings.PermitRootLogin == "no";
    assert config.networking.firewall.enable;
    assert
      lib.sort builtins.lessThan config.networking.firewall.allowedTCPPorts == [
        22
        443
      ];
    assert api.RANGE_LISTEN == "127.0.0.1:${runner.environment.RANGE_AGENT_API_PORT}";
    assert
      ingress.environment.AINIGMA_INGRESS_LISTEN == "127.0.0.1:${gateway.environment.RANGE_INGRESS_PORT}";
    assert worker.ingressListenPort < 1024;
    assert api.RANGE_RUNNER_SLOTS == slots && runner.environment.RANGE_RUNNER_CONCURRENCY == slots;
    assert builtins.all
      (unit: unit.wantedBy == [ ] && builtins.elem "ainigma-range-credentials.service" unit.requires)
      [
        services.ainigma-range-api
        runner
        gateway
        sandbox
        builder
        ingress
      ];
    assert !(gateway.serviceConfig ? EnvironmentFile);
    assert buildUser != "root" && !(builtins.elem buildUser config.nix.settings.trusted-users);

    # The challenge checkout remains on the durable volume in both database layouts.
    assert config.fileSystems.${state}.device == "/dev/disk/by-label/ainigma-range";
    assert config.fileSystems.${state}.fsType == "ext4";
    assert builtins.all (unit: unit.unitConfig.AssertPathIsMountPoint == state) [
      credentials
      builder
      catalog
      platform
    ];
    assert builtins.all (unit: builtins.elem state unit.unitConfig.RequiresMountsFor) [
      credentials
      builder
    ];
    assert catalog.environment.RANGE_CHALLENGE_ROOT == "${state}/challenges";
    assert catalog.environment.RANGE_CHALLENGE_ROOT == builder.environment.AINIGMA_CHALLENGE_ROOT;
    assert builtins.elem "${state}/challenges/.git" catalog.serviceConfig.ReadWritePaths;
    assert builtins.elem catalog.serviceConfig.Group builder.serviceConfig.SupplementaryGroups;
    assert catalog.serviceConfig.Group != ingress.serviceConfig.Group;

    # These three services share one host-local rootless Podman store.
    assert usesWorkerStorage config;
    assert !(builtins.hasAttr workerState config.fileSystems);
    assert sandbox.serviceConfig.StateDirectory == builtins.baseNameOf workerState;
    assert sandbox.serviceConfig.StateDirectoryMode == "0700";
    assert sandbox.environment.AINIGMA_SANDBOX_STATE_DIR == workerState;
    assert (sandbox.unitConfig.RequiresMountsFor or [ ]) == [ ];
    assert sandbox.unitConfig.AssertPathIsMountPoint == "!${workerState}";
    assert
      sandbox.unitConfig.AssertPathIsDirectory == [
        "|!${state}/worker/.local/share/containers/storage"
        "|${workerState}/.local/share/containers/storage"
      ];
    assert builtins.elem "ainigma-sandbox-worker.service" builder.requires;
    assert builtins.elem "ainigma-sandbox-worker.service" builder.after;
    assert builtins.all
      (
        unit:
        unit.environment.HOME == workerState
        && unit.environment.XDG_RUNTIME_DIR == sandbox.environment.XDG_RUNTIME_DIR
        && unit.environment.CONTAINERS_CONF == sandbox.environment.CONTAINERS_CONF
        && unit.serviceConfig.User == sandbox.serviceConfig.User
        && unit.serviceConfig.Group == sandbox.serviceConfig.Group
        && unit.serviceConfig.ProtectSystem == "strict"
        && builtins.elem workerState unit.serviceConfig.ReadWritePaths
      )
      [
        sandbox
        builder
        prune
      ];
    assert lib.hasPrefix "${workerState}/" builder.environment.WORKDIR;
    assert lib.hasPrefix "${workerState}/" builder.environment.TMPDIR;
    assert prepares builder builder.environment.WORKDIR;
    assert prepares builder builder.environment.TMPDIR;
    assert prune.unitConfig.ConditionPathIsMountPoint == "!${workerState}";
    assert prune.unitConfig.ConditionPathIsDirectory == workerState;
    assert prune.environment.WORKDIR == builder.environment.WORKDIR;
    assert prepares prune prune.environment.WORKDIR;
    assert prune.environment.PODMAN_CACHE_RETENTION_HOURS == "168";
    assert worker.minFreeGiB == 15;
    assert platform.environment.RANGE_MIN_FREE_GIB == toString worker.minFreeGiB;
    assert
      prune.environment.PODMAN_MIN_FREE_GIB
      == toString (worker.minFreeGiB + worker.totalSandboxStorageGiB);

    # Evaluation containers keep a separate rootless store.
    assert !(runner.environment ? CONTAINERS_STORAGE_CONF);
    assert !(builtins.hasAttr runnerState config.fileSystems);
    assert runner.environment.HOME == runnerState;
    assert runner.environment.XDG_RUNTIME_DIR != sandbox.environment.XDG_RUNTIME_DIR;
    assert runner.serviceConfig.StateDirectory == builtins.baseNameOf runnerState;
    assert runner.serviceConfig.StateDirectoryMode == "0700";
    assert runner.serviceConfig.User != sandbox.serviceConfig.User;
    assert runner.serviceConfig.Group != sandbox.serviceConfig.Group;
    assert runner.serviceConfig.ProtectSystem == "strict";

    # Keep the challenge sandbox runtime profile and per-sandbox limits.
    assert sandbox.environment.AINIGMA_SANDBOX_RUNTIME == "podman";
    assert sandbox.environment.AINIGMA_SANDBOX_ISOLATION_PROFILE == "standard";
    assert sandbox.environment.AINIGMA_SANDBOX_CPUS == toString execution.sandbox_cpus;
    assert sandbox.environment.AINIGMA_SANDBOX_MAX_CPUS == toString execution.sandbox_cpus;
    assert sandbox.environment.AINIGMA_SANDBOX_MEMORY_MIB == toString execution.sandbox_memory_mib;
    assert sandbox.environment.AINIGMA_SANDBOX_MAX_MEMORY_MIB == toString execution.sandbox_memory_mib;

    assert !config.system.autoUpgrade.enable;
    assert builtins.elem "/etc/ainigma-range-auto-deploy" platform.unitConfig.ConditionPathExists;
    assert platform.environment.RANGE_ACP_READY_FILE == api.RANGE_ACP_READY_FILE;
    assert builtins.all (unit: unit.environment.RANGE_PROBE_HOST == probeHost) [
      platform
      catalog
    ];
    builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;

  adminKeys = local.users.users.cloud-user.openssh.authorizedKeys.keys;
  remoteServices = remote.systemd.services;
in
assert adminKeys != [ ] && remote.users.users.cloud-user.openssh.authorizedKeys.keys == adminKeys;
assert builtins.all (
  host:
  lib.intersectLists adminKeys (host.config.users.users.cloud-user.openssh.authorizedKeys.keys or [ ])
  == [ ]
) (builtins.attrValues (builtins.removeAttrs hosts [ "ainigma-range" ]));

# Registration is explicit, and database admin credentials stay on the database host.
assert local.ainigma.challengeWorkers.maxSandboxes == 8;
assert local.ainigma.challengeWorkers.sandboxStorageGiB == 1;
assert local.ainigma.challengeWorkers.sandboxOverlayGiB == 1;
assert local.ainigma.challengeWorkers.totalSandboxCpus == 8 * execution.sandbox_cpus;
assert local.ainigma.challengeWorkers.totalSandboxMemoryMiB == 8 * execution.sandbox_memory_mib;
assert local.ainigma.challengeWorkers.totalSandboxStorageGiB == 16;
assert local.ainigma.rangeRunner.concurrency == 8;
assert local.systemd.services.ainigma-podman-prune.environment.PODMAN_MIN_FREE_GIB == "31";
assert remote.ainigma.rangeRunner.concurrency == 1;
assert
  local.ainigma.supabase.enable && local.systemd.services.ainigma-range-register.wantedBy == [ ];
assert builtins.elem state
  local.systemd.services.ainigma-range-bootstrap.unitConfig.RequiresMountsFor;
assert local.systemd.services.ainigma-range-bootstrap.unitConfig.AssertPathIsMountPoint == state;
assert builtins.elem state local.systemd.services.supabase.unitConfig.RequiresMountsFor;
assert local.systemd.services.supabase.unitConfig.ConditionPathIsMountPoint == state;
assert local.systemd.services.supabase.serviceConfig.WorkingDirectory == "${state}/supabase";
assert !(local.systemd.services.supabase.environment ? CONTAINERS_STORAGE_CONF);
assert
  local.virtualisation.containers.storage.rootful.settings.storage.graphroot == "${state}/containers";
assert !remote.ainigma.supabase.enable;
assert
  !(
    remoteServices ? supabase
    || remoteServices ? ainigma-range-register
    || remoteServices ? ainigma-range-bootstrap
  );
assert !(remote.environment.etc ? "ainigma/supabase");
assert !(remoteServices.ainigma-range-credentials.serviceConfig ? LoadCredential);
assert lib.hasPrefix "range.env:/"
  remoteServices.ainigma-range-credentials.serviceConfig.LoadCredentialEncrypted;
assert remoteServices.ainigma-range-api.environment.RANGE_SUPABASE_URL == database.authOrigin;
assert remoteServices.ainigma-range-credentials.environment.RANGE_DATABASE_HOST == database.host;
assert builtins.all (a: a.assertion) observer.assertions;
assert observer.systemd.services.ainigma-range-register.wantedBy == [ ];
assert
  observer.systemd.services.ainigma-range-register.environment.RANGE_SANDBOX_UID
  == toString remote.ainigma.challengeWorkers.sandboxWorkerUid;
assert
  !(
    observer.systemd.services ? ainigma-range-api || observer.systemd.services ? ainigma-range-deploy
  );
assert !(hosts.ainigma-data.config.systemd.services ? ainigma-range-deploy);
assert !(hosts.ainigma-data-bootstrap.config.system.autoUpgrade.enable);
# Teaching workers use the same storage configuration with their default cache policy.
assert hosts.ainigma-worker.config.ainigma.challengeWorkers.isolationProfile == "setuid-exercise";
assert builtins.all
  (
    host:
    let
      # The deployment supplies the private teaching source outside the flake.
      worker =
        (host.extendModules {
          modules = [
            { ainigma.artifactBuilder.source = lib.mkDefault ../../../cyber-range/tests/challenges; }
          ];
        }).config;
      prune = worker.systemd.services.ainigma-podman-prune;
    in
    usesWorkerStorage worker
    && prune.environment.PODMAN_CACHE_RETENTION_HOURS == "0"
    && prune.environment.PODMAN_MIN_FREE_GIB == "0"
  )
  [
    hosts.ainigma-worker
    hosts.ainigma-staging-worker
  ];
# The worker compiles these deadlines from the shared execution policy.
assert execution.sandbox_create_seconds == 90;
assert execution.sandbox_command_seconds == 30;
assert execution.sandbox_image_seconds == 300;
assert execution.sandbox_ready_seconds == 30;
assert storage.driver == "overlay";
assert storage.graphroot == "${workerState}/.local/share/containers/storage";
assert storage.runroot == "/run/${builtins.baseNameOf workerState}/containers";
assert storage.options.overlay.mount_program == "${pkgs.fuse-overlayfs}/bin/fuse-overlayfs";
pkgs.writeText "range-hosts.json" (
  builtins.toJSON {
    local = application local;
    remote = application remote;
    image = builtins.unsafeDiscardStringContext local.system.build.openstackImage.drvPath;
  }
)
