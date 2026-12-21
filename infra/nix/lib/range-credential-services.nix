# Both the colocated and dedicated database host register the application's
# worker identities. Only the app host in remote mode consumes an export.
{
  pkgs,
  application,
  databasePort,
  environmentFile,
  databaseUnit ? null,
  forwardedAddress ? null,
  remote ? null,
}:
let
  inherit (pkgs) lib;
  workers = application.challengeWorkers;
  dependencies = lib.optional (databaseUnit != null) databaseUnit;
  network = lib.optional (remote != null) "network-online.target";
  local = remote == null;
  python = pkgs.python3.withPackages (ps: [ ps.psycopg ]);
  unit = action: {
    requires = dependencies;
    wants = network;
    after = dependencies ++ network;
    environment =
      if local then
        {
          RANGE_DATABASE_PORT = toString databasePort;
          RANGE_CATALOG = application.rangeCredentials.catalog;
          RANGE_INGRESS_UID = toString workers.ingressUid;
          RANGE_SANDBOX_UID = toString workers.sandboxWorkerUid;
          RANGE_WORKER_SOCKET = workers.workerSocketPath;
        }
      else
        {
          RANGE_DATABASE_HOST = remote.host;
          RANGE_DATABASE_PORT = toString remote.port;
        };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${python}/bin/python3 -I ${../scripts/range-credentials.py} ${action}";
      TimeoutStartSec = "60s";
      UMask = "0077";
      LimitCORE = 0;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateDevices = true;
      PrivateTmp = true;
    }
    // (
      if local then
        {
          LoadCredential = "supabase.env:${environmentFile}";
          RestrictAddressFamilies = [ "AF_INET" ];
          IPAddressDeny = "any";
          IPAddressAllow = [ "127.0.0.1" ] ++ lib.optional (forwardedAddress != null) forwardedAddress;
        }
      else
        {
          LoadCredentialEncrypted = "range.env:/etc/credstore.encrypted/ainigma-range";
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
        }
    );
  };
in
{
  # Never run registration from a boot, upgrade, or recovery dependency.
  ainigma-range-register = lib.mkIf local (
    (unit "register")
    // {
      description = "Register a new range host and generate its Vault credentials";
    }
  );

  ainigma-range-credentials = lib.recursiveUpdate (unit (if local then "load" else "remote")) {
    description = "Verify range logins and load per-service credentials";
    partOf = dependencies;
    serviceConfig = {
      RemainAfterExit = true;
      RuntimeDirectory = "ainigma-range-credentials";
      RuntimeDirectoryMode = "0700";
      ExecStartPre = pkgs.writeShellScript "check-range-credential-storage" ''
        test "$(${pkgs.coreutils}/bin/stat -fc %T "$RUNTIME_DIRECTORY")" = tmpfs
      '';
    };
  };
}
