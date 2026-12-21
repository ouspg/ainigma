{
  config,
  lib,
  pkgs,
  ingressWorkerPackage ? null,
  sandboxWorkerPackage ? null,
  ...
}:
let
  cfg = config.ainigma.challengeWorkers;
  challengePort = 31337;
  socketDirectory = builtins.dirOf cfg.workerSocketPath;
  artifactDirectory = "/var/lib/ainigma-sandbox-worker/artifacts";
  ingressUsesSops = cfg.ingressSopsFile != null;
  sandboxUsesSops = cfg.sandboxWorkerSopsFile != null;
  ingressEnvironmentFile =
    if ingressUsesSops then
      config.sops.templates."ainigma-ingress.env".path
    else if cfg.ingressEnvironmentFile != null then
      cfg.ingressEnvironmentFile
    else
      "/dev/null";
  sandboxEnvironmentFile =
    if sandboxUsesSops then
      config.sops.templates."ainigma-sandbox-worker.env".path
    else if cfg.sandboxWorkerEnvironmentFile != null then
      cfg.sandboxWorkerEnvironmentFile
    else
      "/dev/null";
  podmanContainersConf = pkgs.writeText "ainigma-podman-containers.conf" ''
    [engine]
    cgroup_manager = "cgroupfs"
    events_logger = "file"
    runtime = "crun"
  '';
  workerPreflight = pkgs.writeShellScript "ainigma-sandbox-worker-preflight" ''
    set -eu
    ${
      if cfg.runtime == "smolvm" then
        ''
          if [ ! -c /dev/kvm ] || [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
            echo "the SmolVM backend requires readable and writable /dev/kvm" >&2
            exit 1
          fi
        ''
      else
        ''
          if [ "$(${pkgs.podman}/bin/podman --remote=false info --format '{{.Host.Security.Rootless}}')" != true ]; then
            echo "the Podman backend must run rootless" >&2
            exit 1
          fi
          if [ "$(${pkgs.coreutils}/bin/stat -fc %T /sys/fs/cgroup)" != cgroup2fs ]; then
            echo "the Podman backend requires cgroup v2 resource enforcement" >&2
            exit 1
          fi
          ${pkgs.podman}/bin/podman --remote=false unshare true
        ''
    }
    ${lib.optionalString cfg.localTarArtifacts ''
      if [ ! -d ${artifactDirectory} ]; then
        echo "local artifact directory ${artifactDirectory} is absent" >&2
        exit 1
      fi
    ''}
  '';
in
{
  options.ainigma.challengeWorkers = {
    enable = lib.mkEnableOption "the colocated Ainigma sandbox and challenge ingress workers";
    admissionEnabled = lib.mkEnableOption "new public challenge admissions";

    ingressPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = ingressWorkerPackage;
      description = "The ainigma-ingress-worker package.";
    };
    sandboxWorkerPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = sandboxWorkerPackage;
      description = "The ainigma-sandbox-worker package.";
    };
    runtime = lib.mkOption {
      type = lib.types.enum [
        "smolvm"
        "podman"
      ];
      default = "podman";
      description = "Process-wide sandbox runtime; a state directory never mixes runtimes.";
    };
    smolvmEngine = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        The `smolvm` engine binary the SmolVM runtime drives, with the same major and minor
        version and at least the patch level of the worker's `smolmachines` SDK. Required by that runtime:
        the worker never downloads an engine at runtime.
      '';
    };
    isolationProfile = lib.mkOption {
      type = lib.types.enum [
        "standard"
        "setuid-exercise"
      ];
      default = "standard";
      description = ''
        Trusted Podman isolation profile. setuid-exercise omits only
        no-new-privileges so the intended setuid challenge path can work.
      '';
    };
    ingressSopsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Host-recipient SOPS file containing AINIGMA_INGRESS_DATABASE_URL.";
    };
    sandboxWorkerSopsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Host-recipient SOPS file containing AINIGMA_SANDBOX_WORKER_DATABASE_URL.";
    };
    ingressEnvironmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime-only systemd EnvironmentFile used instead of ingressSopsFile.";
    };
    sandboxWorkerEnvironmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime-only systemd EnvironmentFile used instead of sandboxWorkerSopsFile.";
    };
    publicHost = lib.mkOption {
      type = lib.types.str;
      default = "challenge.ainigma.ouspg.org";
      description = "Public challenge host stored in sandbox connection descriptors.";
    };
    ingressListenPort = lib.mkOption {
      type = lib.types.port;
      default = challengePort;
      description = ''
        Worker-host TCP port used by ingress. This differs from the public port
        only when a proxy on the same host already owns it.
      '';
    };
    ingressListenAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Native ingress bind address.";
    };
    ingressOpenFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open the ingress listener in the NixOS firewall when admission is enabled.";
    };
    ingressFirewallInterfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Open the ingress listener only on these network interfaces; an empty list uses the host-wide firewall rule.";
    };
    guestPort = lib.mkOption {
      type = lib.types.port;
      default = challengePort;
      description = "TCP port exposed by the sandbox image's challenge service.";
    };
    workerSocketPath = lib.mkOption {
      type = lib.types.str;
      default = "/run/ainigma-challenge/worker.sock";
      description = "Protected local ingress-to-sandbox-worker Unix socket.";
    };
    ingressUid = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 620;
      description = "Stable UID registered as the ingress peer identity.";
    };
    sandboxWorkerUid = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 621;
      description = "Stable UID registered as the worker endpoint peer identity.";
    };
    portRangeStart = lib.mkOption {
      type = lib.types.port;
      default = 40000;
      description = "First worker-owned sandbox loopback port.";
    };
    portRangeSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 100;
      description = "Size of this worker's disjoint sandbox loopback port range.";
    };
    maxSessions = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1024;
      description = "Bound applied independently by each colocated relay.";
    };
    maxSandboxes = lib.mkOption {
      type = lib.types.ints.between 1 65535;
      default = 2;
      description = "Maximum concurrently reserved sandboxes on this host.";
    };
    maxInflightProvisions = lib.mkOption {
      type = lib.types.ints.positive;
      default = cfg.maxSandboxes;
      description = "Maximum concurrent sandbox starts on this host.";
    };
    sandboxCpus = lib.mkOption {
      type = lib.types.ints.between 1 16;
      default = 1;
      description = "CPU ceiling per sandbox. A task may request fewer CPUs.";
    };
    sandboxMemoryMiB = lib.mkOption {
      type = lib.types.ints.between 64 65536;
      default = 512;
      description = "Memory ceiling per sandbox. A task may request less memory.";
    };
    sandboxStorageGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Fixed persistent storage reservation for each admitted sandbox.";
    };
    sandboxOverlayGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Fixed writable overlay reservation for each admitted sandbox.";
    };
    totalSandboxCpus = lib.mkOption {
      type = lib.types.ints.between 1 255;
      default = 2;
      description = "Aggregate CPU quota budget for sandbox admission; intentional overcommit may exceed physical cores.";
    };
    totalSandboxMemoryMiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1024;
      description = "Aggregate sandbox memory-limit budget; overcommitting physical RAM risks host OOM.";
    };
    totalSandboxStorageGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8;
      description = "Host disk budget available to all managed sandbox storage and overlays.";
    };
    localTarArtifacts = lib.mkEnableOption ''
      digest-checked file:// artifacts below ${artifactDirectory} for the Linux pilot
    '';
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.ingressPackage != null;
        message = "ainigma.challengeWorkers.ingressPackage is required";
      }
      {
        assertion = cfg.sandboxWorkerPackage != null;
        message = "ainigma.challengeWorkers.sandboxWorkerPackage is required";
      }
      {
        assertion = cfg.runtime != "smolvm" || cfg.smolvmEngine != null;
        message = "ainigma.challengeWorkers.smolvmEngine is required by the smolvm runtime";
      }
      {
        assertion = ingressUsesSops != (cfg.ingressEnvironmentFile != null);
        message = "set exactly one of ainigma.challengeWorkers.ingressSopsFile and ingressEnvironmentFile";
      }
      {
        assertion = sandboxUsesSops != (cfg.sandboxWorkerEnvironmentFile != null);
        message = "set exactly one of ainigma.challengeWorkers.sandboxWorkerSopsFile and sandboxWorkerEnvironmentFile";
      }
      {
        assertion = cfg.portRangeStart + cfg.portRangeSize - 1 <= 65535;
        message = "ainigma.challengeWorkers sandbox port range must fit within TCP ports";
      }
      {
        assertion = cfg.portRangeSize >= cfg.maxSandboxes;
        message = "ainigma.challengeWorkers.portRangeSize must cover maxSandboxes";
      }
      {
        assertion = cfg.maxInflightProvisions <= cfg.maxSandboxes;
        message = "ainigma.challengeWorkers.maxInflightProvisions must not exceed maxSandboxes";
      }
      {
        assertion = cfg.sandboxCpus * cfg.maxSandboxes <= cfg.totalSandboxCpus;
        message = "ainigma.challengeWorkers totalSandboxCpus must cover maxSandboxes at the CPU ceiling";
      }
      {
        assertion = cfg.sandboxMemoryMiB * cfg.maxSandboxes <= cfg.totalSandboxMemoryMiB;
        message = "ainigma.challengeWorkers totalSandboxMemoryMiB must cover maxSandboxes at the memory ceiling";
      }
      {
        assertion =
          (cfg.sandboxStorageGiB + cfg.sandboxOverlayGiB) * cfg.maxSandboxes <= cfg.totalSandboxStorageGiB;
        message = "ainigma.challengeWorkers totalSandboxStorageGiB must cover maxSandboxes at the fixed sandbox profile";
      }
      {
        assertion = lib.hasPrefix "/run/" cfg.workerSocketPath;
        message = "ainigma.challengeWorkers.workerSocketPath must be below /run";
      }
      {
        assertion = !cfg.ingressOpenFirewall || config.networking.firewall.enable;
        message = "ainigma.challengeWorkers ingressOpenFirewall requires the NixOS firewall";
      }
    ];

    users.groups.ainigma-challenge = { };
    users.users.ainigma-ingress = {
      isSystemUser = true;
      uid = cfg.ingressUid;
      group = "ainigma-challenge";
    };
    users.users.ainigma-sandbox-worker = {
      isSystemUser = true;
      uid = cfg.sandboxWorkerUid;
      group = "ainigma-challenge";
      home = "/var/lib/ainigma-sandbox-worker";
      extraGroups = lib.optional (cfg.runtime == "smolvm") "kvm";
      subUidRanges = lib.optionals (cfg.runtime == "podman") [
        {
          startUid = 200000;
          count = cfg.maxSandboxes * 65536;
        }
      ];
      subGidRanges = lib.optionals (cfg.runtime == "podman") [
        {
          startGid = 200000;
          count = cfg.maxSandboxes * 65536;
        }
      ];
    };

    virtualisation.podman.enable = cfg.runtime == "podman";
    security.apparmor.enable = cfg.runtime == "podman";

    systemd.tmpfiles.rules = [
      "d ${socketDirectory} 0750 ainigma-sandbox-worker ainigma-challenge -"
    ]
    ++ lib.optional cfg.localTarArtifacts "d ${artifactDirectory} 0700 ainigma-sandbox-worker ainigma-challenge -";

    sops.secrets.ainigma-ingress-database-url = lib.mkIf ingressUsesSops {
      sopsFile = cfg.ingressSopsFile;
      key = "AINIGMA_INGRESS_DATABASE_URL";
      owner = "ainigma-ingress";
      group = "ainigma-challenge";
      mode = "0400";
    };
    sops.secrets.ainigma-sandbox-worker-database-url = lib.mkIf sandboxUsesSops {
      sopsFile = cfg.sandboxWorkerSopsFile;
      key = "AINIGMA_SANDBOX_WORKER_DATABASE_URL";
      owner = "ainigma-sandbox-worker";
      group = "ainigma-challenge";
      mode = "0400";
    };
    sops.templates."ainigma-ingress.env" = lib.mkIf ingressUsesSops {
      owner = "ainigma-ingress";
      group = "ainigma-challenge";
      mode = "0400";
      content = ''
        AINIGMA_INGRESS_DATABASE_URL=${config.sops.placeholder."ainigma-ingress-database-url"}
      '';
      restartUnits = lib.optional cfg.admissionEnabled "ainigma-ingress-worker.service";
    };
    sops.templates."ainigma-sandbox-worker.env" = lib.mkIf sandboxUsesSops {
      owner = "ainigma-sandbox-worker";
      group = "ainigma-challenge";
      mode = "0400";
      content = ''
        AINIGMA_SANDBOX_WORKER_DATABASE_URL=${config.sops.placeholder."ainigma-sandbox-worker-database-url"}
      '';
      restartUnits = [ "ainigma-sandbox-worker.service" ];
    };

    systemd.services.ainigma-sandbox-worker = {
      description = "Ainigma offering-scoped sandbox worker";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ] ++ lib.optional sandboxUsesSops "sops-install-secrets.service";
      requires = lib.optional sandboxUsesSops "sops-install-secrets.service";
      environment = {
        AINIGMA_SANDBOX_INGRESS_HOST = cfg.publicHost;
        AINIGMA_SANDBOX_INGRESS_PORT = toString challengePort;
        AINIGMA_SANDBOX_GUEST_PORT = toString cfg.guestPort;
        AINIGMA_SANDBOX_CHALLENGE_SOCKET = cfg.workerSocketPath;
        AINIGMA_SANDBOX_EXPECTED_INGRESS_UID = toString cfg.ingressUid;
        AINIGMA_SANDBOX_MAX_INGRESS_SESSIONS = toString cfg.maxSessions;
        AINIGMA_SANDBOX_MAX_INFLIGHT_PROVISIONS = toString cfg.maxInflightProvisions;
        AINIGMA_SANDBOX_MAX_SANDBOXES = toString cfg.maxSandboxes;
        AINIGMA_SANDBOX_MAX_CPUS = toString cfg.sandboxCpus;
        AINIGMA_SANDBOX_MAX_MEMORY_MIB = toString cfg.sandboxMemoryMiB;
        AINIGMA_SANDBOX_MAX_STORAGE_GIB = toString (cfg.sandboxStorageGiB + cfg.sandboxOverlayGiB);
        AINIGMA_SANDBOX_TOTAL_CPUS = toString cfg.totalSandboxCpus;
        AINIGMA_SANDBOX_TOTAL_MEMORY_MIB = toString cfg.totalSandboxMemoryMiB;
        AINIGMA_SANDBOX_TOTAL_STORAGE_GIB = toString cfg.totalSandboxStorageGiB;
        AINIGMA_SANDBOX_CPUS = toString cfg.sandboxCpus;
        AINIGMA_SANDBOX_MEMORY_MIB = toString cfg.sandboxMemoryMiB;
        AINIGMA_SANDBOX_STORAGE_GIB = toString cfg.sandboxStorageGiB;
        AINIGMA_SANDBOX_OVERLAY_GIB = toString cfg.sandboxOverlayGiB;
        AINIGMA_SANDBOX_PORT_RANGE_START = toString cfg.portRangeStart;
        AINIGMA_SANDBOX_PORT_RANGE_SIZE = toString cfg.portRangeSize;
        AINIGMA_SANDBOX_RUNTIME = cfg.runtime;
        AINIGMA_SANDBOX_ISOLATION_PROFILE = cfg.isolationProfile;
        AINIGMA_SANDBOX_STATE_DIR = "/var/lib/ainigma-sandbox-worker";
        HOME = "/var/lib/ainigma-sandbox-worker";
        XDG_RUNTIME_DIR = "/run/ainigma-sandbox-worker";
        CONTAINERS_CONF = podmanContainersConf;
        RUST_LOG = "info";
      }
      // lib.optionalAttrs (cfg.runtime == "podman") {
        PATH = lib.mkForce "/run/wrappers/bin:${
          lib.makeBinPath [
            pkgs.podman
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
            pkgs.systemd
          ]
        }";
      }
      // lib.optionalAttrs (cfg.runtime == "smolvm") {
        SMOLVM = toString cfg.smolvmEngine;
        SMOLMACHINES_NO_DOWNLOAD = "1";
        SMOLVM_DATA_DIR = "/var/lib/ainigma-sandbox-worker";
      }
      // lib.optionalAttrs cfg.localTarArtifacts {
        AINIGMA_SANDBOX_ARTIFACT_ROOT = artifactDirectory;
      };
      serviceConfig = {
        ExecStart = "${cfg.sandboxWorkerPackage}/bin/ainigma-sandbox-worker";
        ExecStartPre = workerPreflight;
        EnvironmentFile = sandboxEnvironmentFile;
        User = "ainigma-sandbox-worker";
        Group = "ainigma-challenge";
        SupplementaryGroups = lib.optional (cfg.runtime == "smolvm") "kvm";
        StateDirectory = "ainigma-sandbox-worker";
        StateDirectoryMode = "0700";
        RuntimeDirectory = "ainigma-sandbox-worker";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = true;
        Delegate = cfg.runtime == "podman";
        Restart = "on-failure";
        RestartSec = "15s";
        TimeoutStopSec = "45s";
        LimitNOFILE = 16384;
        # Rootless Podman needs the narrowly-scoped setuid newuidmap/newgidmap
        # helpers to install subordinate-ID mappings. Containers still get
        # their own no-new-privileges policy from the selected profile.
        NoNewPrivileges = cfg.runtime != "podman";
        # Not PrivateTmp for podman: systemd removes the private tmp trees when
        # this unit stops, but the rootless Podman session (its pause process)
        # survives it and keeps their mounts, so container networking then fails
        # with "Failed to mount empty tmpfs for pivot_root()". The session needs
        # /tmp and /var/tmp that stay valid, which ReadWritePaths keeps writable
        # under ProtectSystem=strict.
        PrivateTmp = cfg.runtime != "podman";
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [
          "/var/lib/ainigma-sandbox-worker"
          socketDirectory
        ]
        ++ lib.optionals (cfg.runtime == "podman") [
          "/tmp"
          "/var/tmp"
        ];
        RestrictRealtime = true;
        RestrictSUIDSGID = cfg.runtime != "podman";
        ProtectKernelModules = true;
        # Not ProtectKernelTunables: it mounts read-only and masked submounts
        # inside /proc, and this kernel then refuses the fresh procfs that every
        # rootless container or build mounts in its own user namespace ("mount
        # `proc` to `proc`: Operation not permitted"). The worker runs as an
        # unprivileged user, so /proc/sys is root-only for it anyway.
        ProtectKernelTunables = cfg.runtime != "podman";
        # VMM/conmon children deliberately survive an ordinary worker restart;
        # the next process adopts them from the engine's own labelled list.
        KillMode = "process";
        UMask = "0007";
      };
    };

    # The shared rootless store grows without bound otherwise: every task
    # build leaves its multi-stage intermediates behind as dangling images, and
    # a sandbox that ends without a destroy keeps its per-instance network. The
    # worker never prunes shared images, and a stopped container is deliberately
    # retained for restart, so the timer reclaims only dangling images and
    # worker-labelled networks that no container references. A generation build
    # in flight is skipped: its temporary images look dangling to Podman.
    systemd.services.ainigma-podman-prune = lib.mkIf (cfg.runtime == "podman") {
      description = "Reclaim unused rootless Podman images and networks";
      environment = {
        HOME = "/var/lib/ainigma-sandbox-worker";
        XDG_RUNTIME_DIR = "/run/ainigma-sandbox-worker";
        CONTAINERS_CONF = podmanContainersConf;
      };
      serviceConfig = {
        Type = "oneshot";
        User = "ainigma-sandbox-worker";
        Group = "ainigma-challenge";
        # The worker's rootless capabilities are kept: tearing down a
        # per-instance network enters the rootless network namespace, and the
        # subordinate-ID helpers must stay usable.
        NoNewPrivileges = false;
        RestrictSUIDSGID = false;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [
          "/var/lib/ainigma-sandbox-worker"
          "/run/ainigma-sandbox-worker"
          "/tmp"
          "/var/tmp"
        ];
        UMask = "0007";
      };
      script = ''
        # The artifact builder is a long-lived claim poller, so its active state
        # alone says nothing about a build. A blocking build always adds a child
        # process to the unit's cgroup, so the cgroup holds exactly one process
        # (the poller) while the shared store is idle. Any state that cannot be
        # established safely skips this prune instead of racing a build. A
        # build started by hand, outside this unit, is not covered.
        builder_state=$(${pkgs.systemd}/bin/systemctl is-active ainigma-artifact-builder.service 2>/dev/null || true)
        case "$builder_state" in
          # No artifact builder on this host, or it is stopped: nothing races.
          inactive | unknown) ;;
          active)
            builder_procs=$(${pkgs.coreutils}/bin/wc -w < /sys/fs/cgroup/system.slice/ainigma-artifact-builder.service/cgroup.procs 2>/dev/null || true)
            if [ "$builder_procs" != "1" ]; then
              echo "a task build is in flight (builder cgroup processes: $builder_procs); skipping this prune"
              exit 0
            fi
            ;;
          *)
            echo "artifact-builder state is $builder_state; skipping this prune"
            exit 0
            ;;
        esac
        # A committed image may have no container yet while provisioning is
        # still queued. Only the owner of the generation may retire it.
        ${pkgs.podman}/bin/podman --remote=false image prune --force --filter dangling=true --filter 'label!=io.ainigma.generation'
        # Keep the label in sync with MANAGED_LABEL/MANAGED_VALUE in
        # crates/ainigma-sandbox-worker/src/sandbox/podman.rs.
        ${pkgs.podman}/bin/podman --remote=false network prune --force --filter label=io.ainigma.sandbox.managed=v1
      '';
    };

    systemd.timers.ainigma-podman-prune = lib.mkIf (cfg.runtime == "podman") {
      description = "Reclaim unused rootless Podman images and networks";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # Every two days, in the same low-traffic window as the host's GC,
        # optimise and upgrade timers, so the reclaim window stays bounded
        # without competing with them. Day 31 is followed by day 1 in the next
        # month, which shortens one interval per 31-day month.
        OnCalendar = "*-*-01/2 05:30";
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
    };

    systemd.services.ainigma-ingress-worker = lib.mkIf cfg.admissionEnabled {
      description = "Ainigma bounded challenge ingress";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "ainigma-sandbox-worker.service"
      ]
      ++ lib.optional ingressUsesSops "sops-install-secrets.service";
      after = [
        "network-online.target"
        "ainigma-sandbox-worker.service"
      ]
      ++ lib.optional ingressUsesSops "sops-install-secrets.service";
      wants = [ "network-online.target" ];
      environment = {
        AINIGMA_INGRESS_LISTEN = "${cfg.ingressListenAddress}:${toString cfg.ingressListenPort}";
        AINIGMA_INGRESS_PUBLIC_AUTHORITY = "${cfg.publicHost}:${toString challengePort}";
        AINIGMA_INGRESS_MAX_SESSIONS = toString cfg.maxSessions;
        RUST_LOG = "info";
      };
      serviceConfig = {
        ExecStart = "${cfg.ingressPackage}/bin/ainigma-ingress-worker";
        EnvironmentFile = ingressEnvironmentFile;
        User = "ainigma-ingress";
        Group = "ainigma-challenge";
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStopSec = "45s";
        LimitNOFILE = 8192;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        UMask = "0077";
      };
    };

    networking.firewall.allowedTCPPorts = lib.optional (
      cfg.admissionEnabled && cfg.ingressOpenFirewall && cfg.ingressFirewallInterfaces == [ ]
    ) cfg.ingressListenPort;
    networking.firewall.interfaces =
      lib.genAttrs (lib.optionals cfg.ingressOpenFirewall cfg.ingressFirewallInterfaces)
        (_: {
          allowedTCPPorts = lib.optional cfg.admissionEnabled cfg.ingressListenPort;
        });
  };
}
