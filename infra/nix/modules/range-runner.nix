{
  apiPort,
  apiEnvironment,
  credentials,
}:
{
  config,
  lib,
  pkgs,
  rangePackages,
  ...
}:
let
  name = "ainigma-range-runner";
  home = "/var/lib/${name}";
  runtime = "/run/${name}";
  ready = "${runtime}/ready";
  worker = config.ainigma.challengeWorkers;
  sandbox = config.users.users.ainigma-sandbox-worker;
  subStart = 2000000;
  slots = config.ainigma.rangeRunner.concurrency;
  runner = "${rangePackages.range-runner}/bin/ainigma-range-runner";
  harness = rangePackages.range-harness-image;
  proxy = rangePackages.range-proxy-image;
  image = archive: "${archive.imageName}:${archive.imageTag}";
  # Read the small, immutable manifest without unpacking the release on every start.
  imageArgs =
    archive:
    let
      manifest = pkgs.runCommand "range-runner-manifest.json" { } ''
        tar -xOzf ${archive} manifest.json > "$out"
      '';
    in
    "${image archive} ${manifest} ${archive}";
  cleanup = "${pkgs.bash}/bin/bash ${../scripts/range-runner-cleanup.sh}";
  # Podman enables cgroup controllers during preflight. Launching another
  # main process from systemd after that can fail with EBUSY. Keep the same
  # main PID in the delegated subgroup through the probes and service exec.
  start = pkgs.writeShellScript "ainigma-range-runner-start" ''
    set -euo pipefail
    (
      export -n RANGE_RUNNER_TOKEN
      unset RANGE_DATABASE_URL RANGE_PUBLISHABLE_KEY NOTIFY_SOCKET
      mkdir -p "$XDG_RUNTIME_DIR" "$TMPDIR"
      [[ $(podman info --format '{{.Host.Security.Rootless}}') == true ]]
      [[ $(stat -fc %T /sys/fs/cgroup) == cgroup2fs ]]
      ${cleanup}
      ${pkgs.bash}/bin/bash ${../scripts/range-runner-images.sh} ${imageArgs harness} ${imageArgs proxy}
      source ${../scripts/range-runner-preflight.sh} ${runner} ${image harness} ${image proxy}
    )
    exec systemd-notify --ready --exec ';' -- "$@"
  '';
in
{
  options.ainigma.rangeRunner.concurrency = lib.mkOption {
    type = lib.types.ints.between 1 8;
    default = lib.min 4 worker.maxSandboxes;
    description = "Simultaneous evaluation trials on the range host.";
  };

  config = {
    assertions = [
      {
        assertion = slots <= worker.maxSandboxes;
        message = "Each evaluation slot needs a sandbox.";
      }
      {
        assertion =
          worker.runtime == "podman"
          && builtins.all (r: r.startUid + r.count <= subStart) sandbox.subUidRanges
          && builtins.all (r: r.startGid + r.count <= subStart) sandbox.subGidRanges;
        message = "Keep the sandbox and runner Podman subordinate ID ranges disjoint.";
      }
    ];
    users.groups.${name} = { };
    users.users.${name} = {
      inherit home;
      isSystemUser = true;
      group = name;
      subUidRanges = [
        {
          startUid = subStart;
          count = 65536;
        }
      ];
      subGidRanges = [
        {
          startGid = subStart;
          count = 65536;
        }
      ];
    };

    systemd.services.ainigma-range-api.environment.RANGE_ACP_READY_FILE = ready;
    systemd.services.${name} = {
      description = "Run bounded Range evaluations in rootless Podman";
      after = [
        "ainigma-range-api.service"
        "ainigma-range-gateway.service"
        "ainigma-artifact-builder.service"
        "ainigma-ingress-worker.service"
      ];
      environment = {
        HOME = home;
        XDG_RUNTIME_DIR = "${runtime}/podman";
        TMPDIR = "${runtime}/trials";
        CONTAINERS_CONF = config.systemd.services.ainigma-sandbox-worker.environment.CONTAINERS_CONF;
        PATH = lib.mkForce "/run/wrappers/bin:${
          lib.makeBinPath [
            pkgs.podman
            pkgs.crun
            pkgs.coreutils
            pkgs.findutils
            pkgs.systemd
            pkgs.curl
            pkgs.jq
          ]
        }";
        RANGE_AGENT_API_PORT = apiPort;
        RANGE_RUNNER_CONCURRENCY = toString slots;
        RANGE_API_BIN = "${rangePackages.range-api}/bin/ainigma-range-api";
      };
      serviceConfig = {
        Type = "notify";
        User = name;
        Group = name;
        StateDirectory = name;
        StateDirectoryMode = "0700";
        RuntimeDirectory = name;
        # The API can stat the readiness marker. Podman and trial directories
        # are private to the runner (umask 0077).
        RuntimeDirectoryMode = "0711";
        EnvironmentFile = apiEnvironment;
        LoadCredential = "gateway-ca.pem:${credentials}/gateway-ca.pem";
        Environment = "RANGE_GATEWAY_CERT=%d/gateway-ca.pem";
        # Only the trusted host calls the API or spawns the plan pipe.
        ExecStart = lib.concatStringsSep " " [
          start
          runner
          "--service --podman"
          "--podman-image ${image harness}"
          "--podman-proxy-image ${image proxy}"
          "--proxy-bin ${rangePackages.range-proxy}/bin/ainigma-range-proxy"
        ];
        ExecStopPost = cleanup;
        # Let the runner release leases before terminating its descendants.
        KillMode = "mixed";
        Restart = "always";
        RestartSec = "10s";
        TimeoutStartSec = "120s";
        # A provider refresh can take 60s before Podman teardown and release.
        TimeoutStopSec = "120s";
        Delegate = true;
        # Leave the delegated root empty for crun's per-container cgroups.
        DelegateSubgroup = "runner";
        TasksMax = 512 + 640 * slots;
        UMask = "0077";
        ProtectHome = true;
        ProtectSystem = "strict";
        ProtectKernelModules = true;
        # Rootless Podman needs newuidmap/newgidmap and writable temporary
        # paths. Both containers drop all caps and set no-new-privileges.
        NoNewPrivileges = false;
        ReadWritePaths = [
          "/tmp"
          "/var/tmp"
        ];
      };
    };
  };
}
