# Evaluate the real host modules in both supported database layouts.
{
  hosts,
  pkgs,
  adminModule,
  probeModule,
  probePackage,
}:
let
  inherit (pkgs) lib;
  local = hosts.ainigma-range.config;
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
      gateway = services.ainigma-range-gateway;
      catalog = services.ainigma-challenges-deploy;
      platform = services.ainigma-range-deploy;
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
      services.ainigma-ingress-worker.environment.AINIGMA_INGRESS_LISTEN
      == "127.0.0.1:${gateway.environment.RANGE_INGRESS_PORT}";
    assert config.ainigma.challengeWorkers.ingressListenPort < 1024;
    assert api.RANGE_RUNNER_SLOTS == slots && runner.environment.RANGE_RUNNER_CONCURRENCY == slots;
    assert builtins.all
      (unit: unit.wantedBy == [ ] && builtins.elem "ainigma-range-credentials.service" unit.requires)
      [
        services.ainigma-range-api
        runner
        gateway
        sandbox
        builder
        services.ainigma-ingress-worker
      ];
    assert !(gateway.serviceConfig ? EnvironmentFile);
    assert runner.serviceConfig.User != sandbox.serviceConfig.User;
    assert buildUser != "root" && !(builtins.elem buildUser config.nix.settings.trusted-users);
    # The sandbox can see builder outputs. Ingress has no catalog access.
    assert builtins.any (dir: lib.hasPrefix "${dir}/" builder.environment.WORKDIR) (
      lib.intersectLists sandbox.serviceConfig.ReadWritePaths builder.serviceConfig.ReadWritePaths
    );
    assert catalog.environment.RANGE_CHALLENGE_ROOT == builder.environment.AINIGMA_CHALLENGE_ROOT;
    assert builtins.elem catalog.serviceConfig.Group builder.serviceConfig.SupplementaryGroups;
    assert catalog.serviceConfig.Group != services.ainigma-ingress-worker.serviceConfig.Group;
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
assert
  local.ainigma.supabase.enable && local.systemd.services.ainigma-range-register.wantedBy == [ ];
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
pkgs.writeText "range-hosts.json" (
  builtins.toJSON {
    local = application local;
    remote = application remote;
    image = builtins.unsafeDiscardStringContext local.system.build.openstackImage.drvPath;
  }
)
