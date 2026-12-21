{
  config,
  lib,
  pkgs,
  supabaseDockerPackage,
  ...
}:
let
  inherit (config.ainigma.rangeDatabase) remote;
  local = remote == null;
  supabase = config.ainigma.supabase;
  state = "/var/lib/ainigma";
  # Use DNS names, never URLs with credentials, paths or query parameters.
  label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?";
  dnsName = "(${label}[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?";
in
{
  imports = [ ./supabase.nix ];

  options.ainigma.rangeDatabase = {
    remote = lib.mkOption {
      default = null;
      description = "Use an independently managed range database and Auth gateway. Null hosts both locally.";
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.strMatching dnsName;
              description = "DNS name on the direct PostgreSQL server certificate.";
            };
            port = lib.mkOption {
              type = lib.types.ints.between 1 65535;
              default = supabaseDockerPackage.databasePort;
              description = "Direct session port on the private database network.";
            };
            authOrigin = lib.mkOption {
              type = lib.types.strMatching "https://${dnsName}";
              description = "HTTPS origin of the Supabase gateway without a path or trailing slash.";
            };
          };
        }
      );
    };
    authOrigin = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "Supabase gateway origin used by the range API.";
    };
  };

  config = lib.mkMerge [
    {
      ainigma.supabase.enable = local;
      ainigma.rangeDatabase.authOrigin = if local then supabase.publicUrl else remote.authOrigin;
    }
    (lib.mkIf local {
      environment.systemPackages = [
        (import ../packages/range-operator.nix {
          inherit pkgs;
          inherit (supabaseDockerPackage) databasePort gatewayListen;
          inherit (supabase) environmentFile;
          inherit (config.ainigma.rangeCredentials) catalog;
        })
      ];
      # Keep the named db-config volume and container environment metadata on Cinder.
      virtualisation.containers.storage.rootful.settings.storage.graphroot = "${state}/containers";
      ainigma.supabase = {
        publicUrl = "http://${supabaseDockerPackage.gatewayListen}";
        environmentService = "ainigma-range-bootstrap.service";
        environmentFile = "/run/ainigma-range-bootstrap/supabase.env";
        encryptedEnvironment = "/etc/credstore.encrypted/ainigma-supabase";
      };
      systemd.services = {
        ainigma-range-bootstrap = {
          description = "Unseal the local Supabase environment";
          unitConfig = {
            RequiresMountsFor = [ state ];
            AssertPathIsMountPoint = state;
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            RuntimeDirectory = "ainigma-range-bootstrap";
            RuntimeDirectoryMode = "0700";
            LoadCredentialEncrypted = "supabase.env:${supabase.encryptedEnvironment}";
            ExecStart = "${pkgs.coreutils}/bin/install -m 0400 %d/supabase.env ${supabase.environmentFile}";
            UMask = "0077";
          };
        };
        supabase = {
          wantedBy = lib.mkForce [ ];
          partOf = [ supabase.environmentService ];
        };
      };
    })
  ];
}
