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
  remote =
    (hosts.ainigma-range.extendModules {
      modules = [
        {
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
    assert !c.system.autoUpgrade.enable;
    assert c.systemd.services.ainigma-range-build.serviceConfig.User == "ainigma-range-build";
    assert !(builtins.elem "ainigma-range-build" c.nix.settings.trusted-users);
    assert
      c.systemd.services.ainigma-range-api.environment.RANGE_MAINTENANCE_FILE
      == "/var/lib/ainigma-deployment/maintenance";
    builtins.unsafeDiscardStringContext c.system.build.toplevel.drvPath;
in
assert local.ainigma.supabase.enable && local.systemd.services ? ainigma-range-register;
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
