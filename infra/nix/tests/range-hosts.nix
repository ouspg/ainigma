# Exercise both sides of the database boundary without building an image.
{
  hosts,
  pkgs,
  adminModule,
  probeModule,
  probePackage,
}:
let
  local = hosts.ainigma-range.config;
  rangeAdminKeys = local.users.users.cloud-user.openssh.authorizedKeys.keys;
  remote =
    (hosts.ainigma-range.extendModules {
      modules = [
        {
          ainigma.rangeDeployment.challengeRepository = "example/private-tracks";
          ainigma.rangeDatabase.remote = {
            host = "db.range.example.org";
            authOrigin = "https://auth.range.example.org";
          };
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
            publicKey =
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI" + pkgs.lib.concatStrings (pkgs.lib.replicate 43 "A");
          };
        }
      ];
    }).config;
  teaching = hosts.ainigma-data.config;
  profile =
    c:
    let
      units = c.systemd.services;
      runner = units.ainigma-range-runner;
      api = units.ainigma-range-api;
      gateway = units.ainigma-range-gateway;
      sandbox = units.ainigma-sandbox-worker;
      builder = units.ainigma-artifact-builder;
      builderWorkDirectory = builder.environment.WORKDIR;
      sharedWritableDirectories = pkgs.lib.intersectLists sandbox.serviceConfig.ReadWritePaths
        builder.serviceConfig.ReadWritePaths;
      platform = units.ainigma-range-deploy;
      challenges = units.ainigma-challenges-deploy;
      timers = c.systemd.timers;
      deployCredentials =
        name:
        pkgs.lib.optional (name == "challenges") "github:/etc/credstore.encrypted/ainigma-${name}-github"
        ++ pkgs.lib.optional (
          c.ainigma.rangeDatabase.remote != null
        ) "probe:/etc/credstore.encrypted/ainigma-range-probe";
      slots = toString c.ainigma.challengeWorkers.maxSandboxes;
      consumers = [
        "ainigma-range-api"
        "ainigma-range-gateway"
        "ainigma-range-runner"
      ];
    in
    assert c.services.openssh.settings.PermitRootLogin == "no";
    assert builtins.all (
      name:
      builtins.elem "${name}.service" c.systemd.targets.ainigma-range.wants
      && units.${name}.wantedBy == [ ]
      && builtins.elem "ainigma-range-credentials.service" units.${name}.requires
      && builtins.elem "ainigma-range-credentials.service" units.${name}.partOf
    ) consumers;
    assert runner.serviceConfig.User != sandbox.serviceConfig.User;
    assert runner.serviceConfig.Delegate && runner.serviceConfig.User == "ainigma-range-runner";
    assert runner.serviceConfig.DelegateSubgroup == "runner";
    assert sandbox.serviceConfig.DelegateSubgroup == "worker";
    assert builder.serviceConfig.DelegateSubgroup == "builder";
    # Podman writes the image ID in the sandbox worker's mount namespace.
    assert
      pkgs.lib.hasPrefix "/" builderWorkDirectory
      && builtins.any (
        directory: pkgs.lib.hasPrefix "${directory}/" builderWorkDirectory
      ) sharedWritableDirectories;
    assert pkgs.lib.hasInfix "--service --podman --podman-image localhost/ainigma-range-harness:"
      runner.serviceConfig.ExecStart;
    assert pkgs.lib.hasInfix "--podman-proxy-image localhost/ainigma-range-proxy:"
      runner.serviceConfig.ExecStart;
    assert
      runner.environment.RANGE_RUNNER_CONCURRENCY == slots && api.environment.RANGE_RUNNER_SLOTS == slots;
    assert api.environment.RANGE_LISTEN == "127.0.0.1:${runner.environment.RANGE_AGENT_API_PORT}";
    assert api.environment.RANGE_CHATGPT_CALLBACK_LISTEN_PORT == "882";
    assert api.environment.RANGE_ACP_READY_FILE == "/run/ainigma-range-runner/ready";
    assert !(api.environment ? RANGE_ACP_HARNESS_AVAILABLE);
    assert runner.serviceConfig.EnvironmentFile == api.serviceConfig.EnvironmentFile;
    assert builtins.elem "/run/ainigma-range-credentials/runner.env" api.serviceConfig.EnvironmentFile;
    assert
      runner.serviceConfig.LoadCredential
      == "gateway-ca.pem:/run/ainigma-range-credentials/gateway-ca.pem";
    assert !(gateway.serviceConfig ? EnvironmentFile);
    assert c.ainigma.challengeWorkers.ingressListenPort < 1024;
    assert
      units.ainigma-ingress-worker.environment.AINIGMA_INGRESS_LISTEN
      == "127.0.0.1:${gateway.environment.RANGE_INGRESS_PORT}";
    assert builtins.elem "gateway.key:/run/ainigma-range-credentials/gateway-key.pem"
      gateway.serviceConfig.LoadCredential;
    assert pkgs.lib.hasInfix "respond /v1/runner/* 404" c.services.caddy.extraConfig;
    assert !c.system.autoUpgrade.enable;
    assert timers.ainigma-range-deploy.timerConfig.OnUnitInactiveSec == "4min";
    assert timers.ainigma-challenges-deploy.timerConfig.OnUnitInactiveSec == "2min";
    assert builtins.elem "/etc/ainigma-range-auto-deploy" platform.unitConfig.ConditionPathExists;
    assert builtins.elem "/etc/credstore.encrypted/ainigma-challenges-github" challenges.unitConfig.ConditionPathExists;
    assert platform.serviceConfig.LoadCredentialEncrypted == deployCredentials "range";
    assert challenges.serviceConfig.LoadCredentialEncrypted == deployCredentials "challenges";
    assert challenges.environment.RANGE_PROBE_HOST == platform.environment.RANGE_PROBE_HOST;
    assert challenges.environment.RANGE_PROBE == platform.environment.RANGE_PROBE;
    assert challenges.environment.RANGE_CHALLENGE_ROOT == builder.environment.AINIGMA_CHALLENGE_ROOT;
    assert challenges.serviceConfig.Group == "ainigma-catalog";
    assert builtins.elem challenges.serviceConfig.Group builder.serviceConfig.SupplementaryGroups;
    assert challenges.serviceConfig.Group != units.ainigma-ingress-worker.serviceConfig.Group;
    assert challenges.serviceConfig.UMask == "0027";
    assert challenges.serviceConfig.ProtectSystem == "strict";
    assert builtins.elem "${c.ainigma.artifactBuilder.source}/.git"
      challenges.serviceConfig.ReadWritePaths;
    assert builtins.all
      (
        unit:
        pkgs.lib.hasInfix "flock -n -E 0 /var/lib/ainigma-deployment/deploy.lock " unit.serviceConfig.ExecStart
      )
      [
        platform
        challenges
      ];
    assert c.systemd.services.ainigma-range-build.serviceConfig.User == "ainigma-range-build";
    assert !(builtins.elem "ainigma-range-build" c.nix.settings.trusted-users);
    assert
      c.systemd.services.ainigma-range-api.environment.RANGE_MAINTENANCE_FILE
      == "/var/lib/ainigma-deployment/maintenance";
    builtins.unsafeDiscardStringContext c.system.build.toplevel.drvPath;
in
assert
  builtins.sort builtins.lessThan (
    map (key: builtins.head (pkgs.lib.splitString " " key)) rangeAdminKeys
  ) == [
    "ssh-ed25519"
    "ssh-rsa"
  ];
assert remote.users.users.cloud-user.openssh.authorizedKeys.keys == rangeAdminKeys;
assert builtins.all (
  host:
  pkgs.lib.intersectLists rangeAdminKeys (
    host.config.users.users.cloud-user.openssh.authorizedKeys.keys or [ ]
  ) == [ ]
) (builtins.attrValues (builtins.removeAttrs hosts [ "ainigma-range" ]));
assert local.ainigma.supabase.enable && local.systemd.services ? ainigma-range-register;
assert
  local.systemd.services.ainigma-challenges-deploy.environment.RANGE_REPOSITORY
  == "Nicceboy/ainigma-challenges";
assert
  remote.systemd.services.ainigma-challenges-deploy.environment.RANGE_REPOSITORY
  == "example/private-tracks";
assert remote.systemd.services.ainigma-range-deploy.environment.RANGE_REPOSITORY == "ouspg/ainigma";
assert !remote.ainigma.supabase.enable;
assert
  !(
    remote.systemd.services ? supabase
    || remote.systemd.services ? ainigma-range-register
    || remote.systemd.services ? ainigma-range-bootstrap
  );
assert !(remote.environment.etc ? "ainigma/supabase");
assert
  remote.systemd.services.ainigma-range-api.environment.RANGE_SUPABASE_URL
  == "https://auth.range.example.org";
assert
  remote.systemd.services.ainigma-range-credentials.environment.RANGE_DATABASE_HOST
  == "db.range.example.org";
assert builtins.all (a: a.assertion) observer.assertions;
assert observer.systemd.services.ainigma-range-register.wantedBy == [ ];
assert
  observer.systemd.services.ainigma-range-register.environment.RANGE_SANDBOX_UID
  == toString remote.ainigma.challengeWorkers.sandboxWorkerUid;
assert
  !(
    observer.systemd.services ? ainigma-range-api || observer.systemd.services ? ainigma-range-deploy
  );
assert builtins.length observer.users.users.ainigma-probe.openssh.authorizedKeys.keys == 1;
assert teaching.ainigma.supabase.enable && teaching.system.autoUpgrade.enable;
assert teaching.ainigma.supabase.environmentService == "sops-install-secrets.service";
assert !(teaching.systemd.services ? ainigma-range-deploy);
assert !(hosts.ainigma-data-bootstrap.config.system.autoUpgrade.enable);
assert
  hosts.ainigma-staging-front.config.system.autoUpgrade.flake
  == "github:ouspg/ainigma#ainigma-staging-front";
pkgs.writeText "range-hosts.json" (
  builtins.toJSON {
    local = profile local;
    remote = profile remote;
    image = builtins.unsafeDiscardStringContext local.system.build.openstackImage.drvPath;
  }
)
