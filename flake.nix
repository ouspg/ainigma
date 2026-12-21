{
  description = "Ainigma NixOS images, hosts, and worker packages";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    # Change this release tag explicitly; the flake lock keeps it immutable.
    crane.url = "github:ipetkov/crane/v0.24.0";
    supabase = {
      url = "github:supabase/supabase?ref=self-hosted%2Fv0.8.2";
      flake = false;
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      crane,
      supabase,
      sops-nix,
      ...
    }:
    let
      system = "x86_64-linux";
      linuxSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      developmentSystems = linuxSystems ++ [ "aarch64-darwin" ];
      stagingPublicSettings = import ./infra/nix/supabase-public.nix "staging";
      productionPublicSettings = import ./infra/nix/supabase-public.nix "production";
      pins = {
        # Registry tags are mutable. Digest pins prevent silent image replacement
        # and make host recovery and rollback reproduce the reviewed image bytes.
        containerImages = {
          supabase = {
            "supabase/studio" = "sha256:94a2a9d2906e8b4109e55159a62e241c3044709a492913ea8edd34b14973d288";
            "envoyproxy/envoy" = "sha256:57e14a549d7bd43c8d3f6d03e8cfa653e037d4b38e133acd9b54f38c524401b4";
            "supabase/gotrue" = "sha256:c0c25187a6b835e65a6f6e6c6b39d090e832d40e6de5186f2c038e0411944232";
            "postgrest/postgrest" = "sha256:c9dc201e555f5d8e37e7f39cdd4df0229774996e213bfd7de8d10ac609030f2c";
            "supabase/realtime" = "sha256:cbcc6a7986fc28b6dcffa798b077d5fb9c69cd25500371ab49147a86d7edbb03";
            "supabase/storage-api" = "sha256:f1546fac6d1c7e345428ac904bfaa7be7cecd50a1f549fe1cf38c628a7b15c85";
            "darthsim/imgproxy" = "sha256:73c5dda13199745b0d2d00e4149d4a589c5b2e205dbf335ca05eca8276b54712";
            "supabase/postgres-meta" =
              "sha256:9a079ac1c94d89629262822a4bd1902d5b1be4adb464e5a0a8fd078aaed72158";
            "supabase/edge-runtime" = "sha256:edd22bef4477b900d5c300e287ce9b18bff9b81a0291bee14ee0b7c7b71a2899";
            "supabase/postgres" = "sha256:f371b5f3f2ac0a05703f33d6e6134515fb2498cab708fb948a0aeb7481467c00";
            "supabase/supavisor" = "sha256:464b93a60ba8c96bc06dad7f241562d6613b2a994922307717b05f432ae415c2";
          };
        };
        podmanCompose.minimumVersion = "1.6.0";
        web = {
          nodejs = "nodejs_24";
          npmHash = "sha256-+gcR3VE/oThrutOWKiksuBNGHLV97fB9brfv523/6Jc=";
          # Match npm-workspace.nix. Use Git-tracked flake inputs only.
          # NPM_FETCHER_VERSION=2 nix shell --inputs-from . nixpkgs#prefetch-npm-deps \
          #   -c prefetch-npm-deps package-lock.json
          npmDepsHash = "sha256-AAFjoONZFmsOHfEeCAmGaD5Ct/aGN+dRJ27wqpt3ARE=";
        };
      };
      stablePackages = nixpkgs.lib.genAttrs developmentSystems (
        targetSystem: import nixpkgs { system = targetSystem; }
      );
      unstablePackages = nixpkgs.lib.genAttrs developmentSystems (
        targetSystem: import nixpkgs-unstable { system = targetSystem; }
      );
      podmanComposePackages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        let
          stable = stablePackages.${targetSystem}.podman-compose;
        in
        if nixpkgs.lib.versionAtLeast stable.version pins.podmanCompose.minimumVersion then
          stable
        else
          unstablePackages.${targetSystem}.podman-compose
      );
      # The Node distribution still bundles npm 11. Share npm 12 with the dev shell.
      npmFor = pkgs:
        let
          npmVersion = (builtins.fromJSON (builtins.readFile ./package.json)).devEngines.packageManager.version;
        in
        pkgs.stdenv.mkDerivation {
          pname = "npm";
          version = npmVersion;
          src = pkgs.fetchurl {
            url = "https://registry.npmjs.org/npm/-/npm-${npmVersion}.tgz";
            hash = pins.web.npmHash;
          };
          nativeBuildInputs = [ pkgs.${pins.web.nodejs} ];
          dontBuild = true;
          installPhase = ''
            mkdir -p "$out/lib/node_modules/npm" "$out/bin"
            cp -R . "$out/lib/node_modules/npm/"
            ln -s "$out/lib/node_modules/npm/bin/npm-cli.js" "$out/bin/npm"
            ln -s "$out/lib/node_modules/npm/bin/npx-cli.js" "$out/bin/npx"
            patchShebangs "$out/lib/node_modules/npm/bin"
          '';
        };
      webInputs = targetSystem: {
        pkgs = stablePackages.${targetSystem};
        src = ./.;
        npm = npmFor stablePackages.${targetSystem};
        inherit (pins.web) nodejs npmDepsHash;
      };
      mkWebPackage = targetSystem: settings:
        import ./infra/nix/packages/web.nix (webInputs targetSystem // settings);
      webPackages = {
        staging = nixpkgs.lib.genAttrs linuxSystems (
          webSystem:
          mkWebPackage webSystem {
            publicAuthMode = "github";
            publicFeatureFinnish = "false";
            publicFeatureNextActivity = "false";
            publicSupabaseUrl = "https://api.staging.ainigma.ouspg.org";
            publicSupabasePublishableKey = stagingPublicSettings.publicSupabasePublishableKey;
          }
        );
        production = nixpkgs.lib.genAttrs linuxSystems (
          webSystem:
          mkWebPackage webSystem {
            publicAuthMode = "github";
            publicFeatureFinnish = "false";
            publicFeatureNextActivity = "false";
            publicSupabaseUrl = "https://api.ainigma.ouspg.org";
            publicSupabasePublishableKey = productionPublicSettings.publicSupabasePublishableKey;
          }
        );
      };
      rustWorkspaces = nixpkgs.lib.genAttrs developmentSystems (
        workerSystem:
        import ./infra/nix/lib/rust-workspace.nix {
          inherit crane;
          pkgs = unstablePackages.${workerSystem};
          root = ./.;
          inherit (pins.web) nodejs;
        }
      );
      externalAccessWorkerPackageSets = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        import ./infra/nix/packages/external-access-worker.nix {
          inherit (rustWorkspaces.${workerSystem}) mkWorker;
          pkgs = stablePackages.${workerSystem};
        }
      );
      sandboxWorkerPackages = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        import ./infra/nix/packages/sandbox-worker.nix {
          inherit (rustWorkspaces.${workerSystem}) mkWorker;
          pkgs = stablePackages.${workerSystem};
        }
      );
      supabaseStateDirectory = "/var/lib/ainigma/supabase";
      rangeWebPackages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem: import ./infra/nix/packages/range-web.nix (webInputs targetSystem)
      );
      rangeRunnerPackages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        import ./infra/nix/packages/range-runner.nix (
          webInputs targetSystem
          // {
            proxy = crateWorkerOutputs.${targetSystem}.range-proxy;
          }
        )
      );
      rangeDependencyOutputs = targetSystem: {
        cargo = rustWorkspaces.${targetSystem}.dependencies;
        vendor = rustWorkspaces.${targetSystem}.dependencies.cargoVendorDir;
        inherit (rangeWebPackages.${targetSystem}) range-web-deps;
        inherit (rangeRunnerPackages.${targetSystem}) range-runner-deps;
      };
      supabaseDockerPackages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        (import ./infra/nix/packages/supabase-docker.nix {
          pkgs = stablePackages.${targetSystem};
          inherit supabase;
          stateDirectory = supabaseStateDirectory;
          images = pins.containerImages.supabase;
        }).supabaseDocker
      );
      workerArgs = {
        ingressWorkerPackage = crateWorkerOutputs.${system}.ingress-worker;
        sandboxWorkerPackage = crateWorkerOutputs.${system}.sandbox-worker;
        artifactBuilderPackage = crateWorkerOutputs.${system}.artifact-builder;
      };
      challengeWorkerModule =
        { pkgs, ... }:
        let
          workerPackages = crateWorkerOutputs.${pkgs.stdenv.hostPlatform.system};
        in
        {
          imports = [
            sops-nix.nixosModules.sops
            ./infra/nix/modules/sops.nix
            ./infra/nix/modules/challenge-workers.nix
          ];
          ainigma.challengeWorkers = {
            ingressPackage = workerPackages.ingress-worker;
            sandboxWorkerPackage = workerPackages.sandbox-worker;
          };
        };
      crateWorkerOutputs = nixpkgs.lib.genAttrs linuxSystems (workerSystem: {
        artifact-builder = rustWorkspaces.${workerSystem}.mkWorker "ainigma-artifact-builder" {
          env.SSL_CERT_FILE = "${stablePackages.${workerSystem}.cacert}/etc/ssl/certs/ca-bundle.crt";
        };
        external-access-worker = externalAccessWorkerPackageSets.${workerSystem}.package;
        external-access-worker-image = externalAccessWorkerPackageSets.${workerSystem}.image;
        ingress-worker = rustWorkspaces.${workerSystem}.mkWorker "ainigma-ingress-worker" { };
        range-proxy = rustWorkspaces.${workerSystem}.mkWorker "ainigma-range-proxy" { };
        range-gateway = rustWorkspaces.${workerSystem}.mkWorker "ainigma-range-gateway" { };
        range-api = rustWorkspaces.${workerSystem}.mkWorker "ainigma-range-api" {
          preCheck = ''
            export SSL_CERT_FILE="${stablePackages.${workerSystem}.cacert}/etc/ssl/certs/ca-bundle.crt"
          '';
        };
        sandbox-worker = sandboxWorkerPackages.${workerSystem};
      });
      rustChecks = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        rustWorkspaces.${workerSystem}.checks
        // {
          inherit (crateWorkerOutputs.${workerSystem})
            artifact-builder
            ingress-worker
            range-api
            range-gateway
            range-proxy
            sandbox-worker
            external-access-worker
            ;
        }
      );
      # Use the exact native packages selected by npm and fix their Linux
      # interpreter in the Nix store. A frozen install can replace node_modules.
      npmTool = pkgs: pname: packageName: installPhase:
        let
          platform = pkgs.stdenv.hostPlatform;
          lock = builtins.fromJSON (builtins.readFile ./package-lock.json);
          package = lock.packages."node_modules/${packageName}";
        in
        pkgs.stdenvNoCC.mkDerivation {
          inherit pname installPhase;
          inherit (package) version;
          src = pkgs.fetchurl {
            url = package.resolved;
            hash = package.integrity;
          };
          nativeBuildInputs = pkgs.lib.optional platform.isLinux pkgs.autoPatchelfHook;
          buildInputs = pkgs.lib.optional platform.isLinux pkgs.stdenv.cc.cc.lib;
          dontStrip = true;
        };
      supabaseCli = pkgs:
        let node = pkgs.stdenv.hostPlatform.node;
        in npmTool pkgs "supabase-cli" "@supabase/cli-${node.platform}-${node.arch}"
          "install -Dm755 bin/supabase $out/bin/supabase";
      rustDevShells = nixpkgs.lib.genAttrs developmentSystems (workerSystem:
        let
          pkgs = stablePackages.${workerSystem};
          node = pkgs.stdenv.hostPlatform.node;
          cli = supabaseCli pkgs;
          # tsrs resolves its standard library relative to its own executable.
          tsrs = npmTool pkgs "tsrs" "@tsrs/linux-${node.arch}-gnu" ''
            install -Dm755 tsrs $out/bin/tsrs
            install -m644 *.d.ts $out/bin/
          '';
          nodeMajor = pkgs.lib.versions.major pkgs.${pins.web.nodejs}.version;
          participantNode = pkgs."nodejs-slim_${nodeMajor}";
          # A standalone Nix shell can have Podman without a host image policy.
          # Scope the fallback to this CLI and the local stack's image sources.
          podmanConfig = pkgs.writeTextDir "containers/policy.json" (builtins.toJSON {
            default = [ { type = "reject"; } ];
            transports =
              let local = [ { type = "insecureAcceptAnything"; } ];
              in {
                containers-storage."" = local;
                docker-archive."" = local;
                docker = pkgs.lib.genAttrs [
                  "docker.io/library/python"
                  "docker.io/library/rust"
                  "docker.io/library/node"
                  "quay.io/podman/stable"
                  "public.ecr.aws/supabase"
                ] (_: local);
              };
          });
          devPodman = pkgs.writeShellScriptBin "podman" ''
            if [[ ! -e "''${XDG_CONFIG_HOME:-$HOME/.config}/containers/policy.json" &&
                  ! -e /etc/containers/policy.json && ! -e /usr/share/containers/policy.json ]]; then
              export XDG_CONFIG_HOME=${podmanConfig}
            fi
            exec ${pkgs.podman}/bin/podman "$@"
          '';
          # Mount only the selected runtime's dependencies in the isolated test process.
          closure = rootPaths: "${pkgs.closureInfo { inherit rootPaths; }}/store-paths";
          participant = pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
            RANGE_BWRAP = "${pkgs.bubblewrap}/bin/bwrap";
            RANGE_PARTICIPANT_NODE = "${participantNode}/bin/node";
          };
          mkDevShell = { teaching }: rustWorkspaces.${workerSystem}.devShell.overrideAttrs (old: participant // {
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
              unstablePackages.${workerSystem}.fish
              pkgs.just
              pkgs.python3
              pkgs.openssl.bin
              pkgs.curl
              pkgs.postgresql_17.out
              pkgs.jq
              cli
            ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
              pkgs.flock
            ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
              devPodman
              podmanComposePackages.${workerSystem}
              pkgs.inotify-tools
              pkgs.util-linux
              pkgs.acl
            ];
            shellHook = (old.shellHook or "") + ''
              export AINIGMA_JUST=${pkgs.just}/bin/just
              if [[ -z "$DATABASE_URL" ]]; then
                export DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres'
              fi
              if [[ -z "$SUPABASE_URL" ]]; then
                export SUPABASE_URL=http://127.0.0.1:54321
              fi
              export PATH="${npmFor pkgs}/bin:$PATH"
              export SUPABASE_CLI_BINARY_OVERRIDE=${cli}/bin/supabase
              ${pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux "export TSRS_BINARY=${tsrs}/bin/tsrs"}
            '' + pkgs.lib.optionalString teaching ''
              if [[ -z "$SUPABASE_PUBLISHABLE_KEY" && "$SUPABASE_URL" == http://127.0.0.1:54321 ]]; then
                if SUPABASE_PUBLISHABLE_KEY="$(${pkgs.coreutils}/bin/timeout 10 "$SUPABASE_CLI_BINARY_OVERRIDE" status -o json 2>/dev/null | jq -er '.PUBLISHABLE_KEY | strings | select(length > 0)')"; then
                  export SUPABASE_PUBLISHABLE_KEY
                else
                  unset SUPABASE_PUBLISHABLE_KEY
                  echo "Teaching Supabase on port 54321 unavailable. Re-enter after startup to load its publishable key." >&2
                fi
              fi
            '' + ''
              if [[ $- == *i* ]]; then
                exec fish
              fi
            '';
          });
        in
        { default = mkDevShell { teaching = true; }; }
        // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # Each range project reads its own credentials at startup.
          range = (mkDevShell { teaching = false; }).overrideAttrs (_:
            let
              fonts = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; };
            in
            {
              RANGE_BROWSER_CLOSURE = closure [ participantNode pkgs.chromium pkgs.playwright-driver fonts ];
              RANGE_BROWSER_FONTS = fonts;
              RANGE_CHROMIUM = "${pkgs.chromium}/bin/chromium";
              RANGE_PLAYWRIGHT = "${pkgs.playwright-driver}/index.mjs";
            });
        });
      cscPoutaModules = [
        ({ modulesPath, ... }: {
          imports = [ "${modulesPath}/../maintainers/scripts/openstack/openstack-image.nix" ];
        })
        ./infra/nix/images/csc-pouta.nix
      ];
      hostModules = cscPoutaModules ++ [
        sops-nix.nixosModules.sops
        ./infra/nix/modules/sops.nix
        ./infra/nix/modules/base.nix
      ];
      teachingUpgrade = role: environment: {
        system.autoUpgrade = {
          enable = true;
          flake = "github:ouspg/ainigma#ainigma-${nixpkgs.lib.optionalString (environment == "staging") "staging-"}${role}";
          dates = "Sun 04:15";
          randomizedDelaySec = "45min";
          allowReboot = false;
        };
      };
      composeArgs = {
        podmanComposePackage = podmanComposePackages.${system};
        podmanComposeMinimumVersion = pins.podmanCompose.minimumVersion;
      };
      mkDataConfiguration =
        deploymentEnvironment:
        supabaseEnvironmentReady:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = composeArgs // {
            externalAccessWorkerPackageSet = externalAccessWorkerPackageSets.${system};
            inherit deploymentEnvironment supabaseEnvironmentReady;
            supabaseDockerPackage = supabaseDockerPackages.${system};
          };
          modules = hostModules ++ [
            (nixpkgs.lib.mkIf supabaseEnvironmentReady (teachingUpgrade "data" deploymentEnvironment))
            ./infra/nix/hosts/ainigma-data.nix
          ];
        };
      mkFrontConfiguration =
        deploymentEnvironment:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit deploymentEnvironment;
            webPackage = webPackages.${deploymentEnvironment}.${system};
          };
          modules = hostModules ++ [
            (teachingUpgrade "front" deploymentEnvironment)
            ./infra/nix/hosts/ainigma-front.nix
          ];
        };
      mkWorkerConfiguration =
        deploymentEnvironment:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = workerArgs // {
            inherit deploymentEnvironment;
          };
          modules = hostModules ++ [
            ./infra/nix/hosts/ainigma-worker.nix
          ];
        };
      nixosConfigurations = {
        ainigma-range = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = workerArgs // composeArgs // {
            rangePackages = {
              supabase-cli = supabaseCli stablePackages.${system};
              inherit (self.packages.${system})
                range-api
                range-gateway
                range-web
                range-probe
                range-runner
                range-proxy
                range-harness-image
                range-proxy-image
                ;
            };
            supabaseDockerPackage = self.packages.${system}.range-supabase;
          };
          modules = hostModules ++ [
            ./infra/nix/hosts/ainigma-range.nix
          ];
        };
        csc-pouta-image = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = cscPoutaModules;
        };

        # Unqualified host targets are the current production deployment.
        ainigma-data = mkDataConfiguration "production" true;
        # First-time production provisioning before the persistent Supabase
        # environment exists. The regular target is used after initialization.
        ainigma-data-bootstrap = mkDataConfiguration "production" false;
        ainigma-front = mkFrontConfiguration "production";
        ainigma-worker = mkWorkerConfiguration "production";

        ainigma-staging-data = mkDataConfiguration "staging" true;
        ainigma-staging-front = mkFrontConfiguration "staging";
        ainigma-staging-worker = mkWorkerConfiguration "staging";
      };
    in
    {
      inherit nixosConfigurations;

      nixosModules = {
        # Import on an independently provisioned Supabase host. Both database
        # operations are manual and read the same worker identity configuration.
        range-database-admin = { pkgs, ... }: {
          systemd.services = import ./infra/nix/lib/range-credential-services.nix {
            inherit pkgs;
            application = nixosConfigurations.ainigma-range.config.ainigma;
            inherit (self.packages.${system}.range-supabase) databasePort;
            environmentFile = "/run/ainigma-range-bootstrap/supabase.env";
          };
        };
        range-database-probe = ./infra/nix/modules/range-database-probe.nix;
        challenge-workers = ./infra/nix/modules/challenge-workers.nix;
        challenge-worker-podman-pilot = {
          imports = [
            challengeWorkerModule
            ./infra/nix/profiles/challenge-worker-podman-pilot.nix
          ];
        };
        # Compatibility names for existing consuming flakes.
        challenge-worker-linux-pilot = self.nixosModules.challenge-worker-podman-pilot;
      };

      packages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        crateWorkerOutputs.${targetSystem}
        // {
          inherit (rangeWebPackages.${targetSystem}) range-web;
          inherit (rangeRunnerPackages.${targetSystem}) range-runner range-harness-image range-proxy-image;
          range-supabase = import ./infra/nix/packages/range-supabase.nix {
            pkgs = stablePackages.${targetSystem};
            supabaseDocker = supabaseDockerPackages.${targetSystem};
          };
          range-probe = import ./infra/nix/packages/range-probe.nix {
            pkgs = stablePackages.${targetSystem};
            inherit (self.packages.${targetSystem}.range-supabase) databasePort;
          };
          # Keep the large Supabase source for host evaluation in CI. The
          # persistent builder also benefits from keeping its toolchains.
          range-ci-inputs = stablePackages.${targetSystem}.linkFarm "range-ci-inputs" (
            rangeDependencyOutputs targetSystem // { inherit supabase; }
          );
          # Optional GC root on a trusted builder. Never part of the deployed closure.
          range-build-inputs = stablePackages.${targetSystem}.linkFarm "range-build-inputs" (
            rangeDependencyOutputs targetSystem // {
              inherit (unstablePackages.${targetSystem}) rustc;
              cargo-tool = unstablePackages.${targetSystem}.cargo;
              inherit (rustWorkspaces.${targetSystem}) linker;
              node = stablePackages.${targetSystem}.${pins.web.nodejs};
              npm = (webInputs targetSystem).npm;
              inherit (rangeWebPackages.${targetSystem}) npmDeps;
              inherit (stablePackages.${targetSystem}) esbuild;
            }
          );
          # Keep the existing controller's store name while rooting just the
          # deployable Range outputs on builders that use the binary cache.
          range-release-inputs = stablePackages.${targetSystem}.linkFarm "range-build-inputs" (
            nixpkgs.lib.getAttrs [
              "artifact-builder"
              "ingress-worker"
              "range-api"
              "range-gateway"
              "range-proxy"
              "sandbox-worker"
              "range-runner"
              "range-web"
              "range-harness-image"
              "range-proxy-image"
              "range-supabase"
              "range-probe"
            ] self.packages.${targetSystem}
          );
          web = webPackages.production.${targetSystem};
          web-staging = webPackages.staging.${targetSystem};
          supabase-docker = supabaseDockerPackages.${targetSystem};
        }
        // nixpkgs.lib.optionalAttrs (targetSystem == system) {
          front-nginx-config =
            nixosConfigurations.ainigma-front.config.environment.etc."nginx/nginx.conf".source;
          openstack-image = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
          range-image = nixosConfigurations.ainigma-range.config.system.build.openstackImage;
          front-image = nixosConfigurations.ainigma-front.config.system.build.openstackImage;
          front-staging-image = nixosConfigurations.ainigma-staging-front.config.system.build.openstackImage;
          ainigma-worker-image = nixosConfigurations.ainigma-worker.config.system.build.openstackImage;
          ainigma-staging-worker-image =
            nixosConfigurations.ainigma-staging-worker.config.system.build.openstackImage;
        }
      );

      checks = rustChecks // {
        ${system} = rustChecks.${system} // {
          range-credentials = import ./infra/nix/tests/range-credentials.nix {
            pkgs = stablePackages.${system};
          };
          range-hosts = import ./infra/nix/tests/range-hosts.nix {
            hosts = nixosConfigurations;
            pkgs = stablePackages.${system};
            adminModule = self.nixosModules.range-database-admin;
            probeModule = self.nixosModules.range-database-probe;
            probePackage = self.packages.${system}.range-probe;
          };
        };
      };

      devShells = rustDevShells;
    };
}
