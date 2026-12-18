# Optional on an independently managed database host. Only the two packaged,
# read-only probes are exposed. No SQL or connection settings come from SSH.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ainigma.rangeDatabaseProbe;
  user = "ainigma-probe";
  command = "${cfg.package}/bin/ainigma-range-probe";
in
{
  options.ainigma.rangeDatabaseProbe = {
    package = lib.mkOption {
      type = lib.types.package;
      description = "Range database probe built from the same reviewed database revision.";
    };
    publicKey = lib.mkOption {
      type = lib.types.strMatching "ssh-ed25519 [a-zA-Z0-9+/]{68}";
      description = "Dedicated deployment probe public key without a comment.";
    };
  };

  config = {
    assertions = [
      {
        assertion = config.services.openssh.enable && config.security.sudo.enable;
        message = "The range database probe requires OpenSSH and sudo.";
      }
      {
        assertion =
          config.services.openssh.settings.AllowUsers == null
          || builtins.elem user config.services.openssh.settings.AllowUsers;
        message = "Include ainigma-probe in the database host's SSH allowlist.";
      }
    ];
    users.groups.${user} = { };
    users.users.${user} = {
      isSystemUser = true;
      group = user;
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = [
        ''restrict,command="/run/wrappers/bin/sudo -n -- ${command}" ${cfg.publicKey}''
      ];
    };
    security.sudo.extraRules = [
      {
        users = [ user ];
        commands = [
          {
            command = ''${command} ""'';
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];
  };
}
