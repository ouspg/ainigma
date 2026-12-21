{
  config,
  lib,
  pkgs,
  supabaseDockerPackage,
  ...
}:
let
  inherit (config.ainigma.rangeDatabase) remote;
in
{
  options.ainigma.rangeCredentials.catalog = lib.mkOption {
    type = lib.types.strMatching "[a-z][a-z0-9-]{2,63}";
    default = "range";
    description = "Managed range catalog shared by the builder and sandbox worker.";
  };

  config.systemd.services = import ../lib/range-credential-services.nix {
    inherit pkgs remote;
    application = config.ainigma;
    inherit (supabaseDockerPackage) databasePort;
    forwardedAddress = if remote == null then supabaseDockerPackage.databaseAddress else null;
    inherit (config.ainigma.supabase) environmentFile;
    databaseUnit = if remote == null then "supabase.service" else null;
  };
}
