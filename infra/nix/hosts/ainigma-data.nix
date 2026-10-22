{
  lib,
  pkgs,
  deploymentEnvironment ? "staging",
  supabaseEnvironmentReady ? true,
  ...
}:
let
  environment = deploymentEnvironment;
in
{
  imports = [
    ../modules/base.nix
    ../modules/external-access-worker.nix
    ../modules/supabase.nix
    ../modules/sops.nix
  ];

  networking.hostName = "ainigma-data";

  sops = lib.mkIf supabaseEnvironmentReady {
    defaultSopsFile =
      if environment == "staging"
      then ../supabase.staging.env
      else ../supabase.production.env;
    secrets.supabase-env = {
      format = "dotenv";
      path = "/run/secrets/supabase.env";
      owner = "root";
      group = "root";
      mode = "0600";
      restartUnits = [ "supabase.service" ];
    };
  };

  ainigma.supabase = {
    enable = supabaseEnvironmentReady;
    publicUrl =
      if environment == "staging"
      then "https://api.staging.ainigma.ouspg.org"
      else "https://api.ainigma.ouspg.org";
    siteUrl =
      if environment == "staging"
      then "https://staging.ainigma.ouspg.org"
      else "https://ainigma.ouspg.org";
  };

  ainigma.externalAccessWorker = {
    enable = supabaseEnvironmentReady;
    sopsFile =
      if environment == "staging"
      then ../secrets/workers/staging/data/ainigma_external_access_worker_staging.yaml
      else ../secrets/workers/production/data/ainigma_external_access_worker_production.yaml;
  };

  systemd.services.ainigma-data-volume-prepare = {
    description = "Prepare the Ainigma Cinder data volume";
    wantedBy = [ "local-fs-pre.target" ];
    requiredBy = [ "var-lib-ainigma.mount" ];
    before = [ "var-lib-ainigma.mount" ];
    after = [ "systemd-udev-trigger.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [
      pkgs.coreutils
      pkgs.e2fsprogs
      pkgs.gnugrep
      pkgs.gnused
      pkgs.systemd
      pkgs.util-linux
    ];
    script = ''
      require_cinder_disk() {
        device="$1"
        max_attempts=60
        attempts="$max_attempts"
        serial=""

        while [ "$attempts" -gt 0 ]; do
          serial=$(udevadm info --query=property --name="$device" 2>/dev/null | sed -n 's/^ID_SERIAL=//p' || true)
          if printf '%s\n' "$serial" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]$'; then
            return 0
          fi

          attempts=$((attempts - 1))
          if [ "$attempts" -gt 0 ]; then
            sleep 1
          fi
        done

        if [ -z "$serial" ]; then
          serial="<missing>"
        fi
        echo "$device does not have the expected Cinder virtio serial after $max_attempts attempts; observed ID_SERIAL=$serial" >&2
        exit 1
      }

      if [ -b /dev/disk/by-label/ainigma-data ]; then
        require_cinder_disk /dev/disk/by-label/ainigma-data
        exit 0
      fi

      if [ ! -b /dev/vdb ]; then
        echo "No labeled Ainigma volume or bootstrap device /dev/vdb was found" >&2
        exit 1
      fi

      require_cinder_disk /dev/vdb

      fs_type=$(blkid -s TYPE -o value /dev/vdb || true)
      fs_label=$(blkid -s LABEL -o value /dev/vdb || true)

      if [ -z "$fs_type" ]; then
        mkfs.ext4 -L ainigma-data /dev/vdb
      elif [ "$fs_type" = ext4 ] && { [ -z "$fs_label" ] || [ "$fs_label" = vdb ]; }; then
        e2label /dev/vdb ainigma-data
      else
        echo "/dev/vdb has unexpected filesystem type or label; refusing to modify it" >&2
        exit 1
      fi

      udevadm trigger --action=change /dev/vdb
      udevadm settle
    '';
  };

  fileSystems."/var/lib/ainigma" = {
    label = "ainigma-data";
    fsType = "ext4";
    options = [
      "nofail"
      "x-systemd.device-timeout=60s"
    ];
  };

  networking.firewall.allowedTCPPorts = [
    22
    443
    5432
    8000
  ];
}
