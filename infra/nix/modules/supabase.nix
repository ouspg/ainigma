{
  config,
  lib,
  pkgs,
  podmanComposePackage,
  podmanComposeMinimumVersion,
  supabaseDockerPackage,
  ...
}: let
  cfg = config.ainigma.supabase;
  # Persistent state lives on the attached Cinder volume.
  persistentMount = "/var/lib/ainigma";
  stateDirectory = "${persistentMount}/supabase";
  envFile = "/run/secrets/supabase.env";

  # Supabase is a headless API/auth backend; the web app users log into is a
  # separate origin. These values are also used when generating a fresh state
  # directory; the active /run/secrets/supabase.env remains the service source.
  publicUrl = cfg.publicUrl;
  siteUrl =
    if cfg.siteUrl == null
    then publicUrl
    else cfg.siteUrl;
  poolerTenantId = cfg.poolerTenantId;

  podmanCompose = podmanComposePackage;
  supabaseDocker = supabaseDockerPackage;

  initializeSupabase = pkgs.writeShellScriptBin "ainigma-supabase-init" ''
    set -eu
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.nodejs
        pkgs.openssl
        pkgs.util-linux
      ]
    }

    if [ "$(id -u)" -ne 0 ]; then
      echo "Run ainigma-supabase-init as root" >&2
      exit 1
    fi

    if ! mountpoint --quiet ${persistentMount}; then
      echo "${persistentMount} is not mounted; refusing to write Supabase state to the root disk" >&2
      exit 1
    fi

    # tmpfiles normally creates this directory at boot, but this command is
    # also used during first-run bootstrap and may be invoked before tmpfiles.
    install -d -m 0700 ${stateDirectory}

    if [ -e ${stateDirectory}/.env ]; then
      echo "Refusing to replace the existing Supabase .env" >&2
      exit 1
    fi

    temporary_directory=$(mktemp -d)
    trap 'rm -rf "$temporary_directory"' EXIT

    cp /etc/ainigma/supabase/.env.example "$temporary_directory/.env"
    cp /etc/ainigma/supabase/docker-compose.yml "$temporary_directory/docker-compose.yml"

    (
      cd "$temporary_directory"
      ${pkgs.dash}/bin/dash /etc/ainigma/supabase/utils/generate-keys.sh --update-env >/dev/null
      ${pkgs.dash}/bin/dash /etc/ainigma/supabase/utils/add-new-auth-keys.sh --update-env >/dev/null
      sed -i \
        -e 's|^DOCKER_SOCKET_LOCATION=.*$|DOCKER_SOCKET_LOCATION=/run/podman/podman.sock|' \
        -e 's|^SUPABASE_PUBLIC_URL=.*$|SUPABASE_PUBLIC_URL=${publicUrl}|' \
        -e 's|^API_EXTERNAL_URL=.*$|API_EXTERNAL_URL=${publicUrl}/auth/v1|' \
        -e 's|^SITE_URL=.*$|SITE_URL=${siteUrl}|' \
        -e 's|^ADDITIONAL_REDIRECT_URLS=.*$|ADDITIONAL_REDIRECT_URLS=|' \
        -e 's|^POOLER_TENANT_ID=.*$|POOLER_TENANT_ID=${poolerTenantId}|' \
        .env
    )

    install -m 0600 "$temporary_directory/.env" ${stateDirectory}/.env.new
    mv ${stateDirectory}/.env.new ${stateDirectory}/.env

    echo "Generated ${stateDirectory}/.env"
    echo "Set the public URLs and authentication settings, then start supabase.service."
  '';
in {
  options.ainigma.supabase = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to run the Supabase service.";
    };

    publicUrl = lib.mkOption {
      type = lib.types.str;
      default = "api.staging.ouspg.org";
      description = "External HTTPS URL of the Supabase API gateway.";
    };

    siteUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "External URL of the frontend used in Auth links and redirects.";
    };

    poolerTenantId = lib.mkOption {
      type = lib.types.str;
      default = "ainigma-v1";
      description = "Supavisor tenant identifier written as POOLER_TENANT_ID into the generated Supabase .env.";
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.versionAtLeast podmanCompose.version podmanComposeMinimumVersion;
        message = "Supabase self-hosting requires podman-compose ${podmanComposeMinimumVersion} or newer";
      }
    ];

    virtualisation.podman = {
      enable = true;
      dockerCompat = true;
      defaultNetwork.settings.dns_enabled = true;
    };

    environment.etc."ainigma/supabase".source = supabaseDocker;

    environment.systemPackages = [
      initializeSupabase
      podmanCompose
    ];

    systemd.tmpfiles.rules = [
      "d ${stateDirectory} 0700 root root -"
      "d ${stateDirectory}/volumes 0750 root root -"
      "d ${stateDirectory}/volumes/db 0750 root root -"
      # Container entrypoints own bind-mount permissions after initialization.
      # Apply defaults only on creation: tmpfiles also runs during activation
      # and must not reset a running database's directory to root:root.
      "d ${stateDirectory}/volumes/db/data :0750 :root :root -"
      "d ${stateDirectory}/volumes/deno-cache :0750 :root :root -"
      "d ${stateDirectory}/volumes/storage :0750 :root :root -"
      "d ${stateDirectory}/volumes/snippets :0750 :root :root -"
    ];

    systemd.services.supabase = lib.mkIf cfg.enable {
      description = "Self-hosted Supabase";
      wantedBy = ["multi-user.target"];
      after = [
        "network-online.target"
        "sops-install-secrets.service"
      ];
      requires = ["sops-install-secrets.service"];
      wants = ["network-online.target"];
      restartTriggers = [supabaseDocker];
      unitConfig = {
        ConditionPathExists = envFile;
        ConditionPathIsMountPoint = persistentMount;
        RequiresMountsFor = [persistentMount];
      };
      path = [pkgs.podman];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        WorkingDirectory = stateDirectory;
        ExecStart = "${podmanCompose}/bin/podman-compose --env-file ${envFile} -f ${supabaseDocker}/docker-compose.yml up -d --wait";
        ExecStop = "${podmanCompose}/bin/podman-compose --env-file ${envFile} -f ${supabaseDocker}/docker-compose.yml down";
        TimeoutStartSec = "30min";
        TimeoutStopSec = "5min";
      };
    };
  };
}
