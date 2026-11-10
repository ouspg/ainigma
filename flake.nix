{
  description = "Ainigma NixOS images, hosts, and worker packages";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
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
        smolvm = {
          version = "1.16.1";
          cargoHash = "sha256-1iLHpN1lBSyfRFtcbdLB3ueJQVFE7lk05/lN0yd2gKQ=";
        };
        podmanCompose.minimumVersion = "1.6.0";
        orbstack.nixosImage = "nixos:25.11";
        web = {
          nodejs = "nodejs_24";
          npmHash = "sha256-6BCvOXUlz+b9wLKZvXSGlHROaiH7R2iVp+yDCaOe/O0=";
          # Recompute it from package-lock.json when the dependency graph changes:
          #   NPM_FETCHER_VERSION=2 nix shell --impure --no-write-lock-file \
          #     --expr '(builtins.getFlake (toString ./.)).inputs.nixpkgs.legacyPackages.aarch64-darwin.prefetch-npm-deps' \
          #     -c prefetch-npm-deps package-lock.json
          # The fetcher version must match `npmDepsFetcherVersion` in
          # infra/nix/packages/web.nix, and one hash serves every system because
          # the v2 cache holds the dependencies of all platforms.
          npmDepsHash = "sha256-r4KDxwd5Ut3y1iLWMNv5gcyyfilbHv7pd0jyzgWADGA=";
        };
      };
      mkLayeredImage =
        {
          builder,
          name,
          contents,
          config,
          tag ? "latest",
        }:
        let
          cacheKey = builtins.hashString "sha256" (
            builtins.toJSON {
              inherit config name tag;
              contents = map toString contents;
            }
          );
        in
        (builder {
          inherit contents name tag;
          config = config // {
            Labels."org.ainigma.nix-image" = cacheKey;
          };
        }).overrideAttrs
          (old: {
            passthru = (old.passthru or { }) // {
              inherit cacheKey;
            };
          });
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
      mkWebPackage =
        webSystem: settings:
        import ./infra/nix/packages/web.nix (
          {
            pkgs = stablePackages.${webSystem};
            src = ./.;
            inherit (pins.web) nodejs npmHash npmDepsHash;
          }
          // settings
        );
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
          inherit (pins) smolvm;
          inherit (pins.web) nodejs;
        }
      );
      externalAccessWorkerPackageSets = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        import ./infra/nix/packages/external-access-worker.nix {
          inherit (rustWorkspaces.${workerSystem}) mkWorker;
          inherit mkLayeredImage;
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
      artifactBuilderSources = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        stablePackages.${workerSystem}.runCommand "ainigma-assignment-source" {
          src = ./crates/ainigma-artifact-builder/assignments;
        } ''
          mkdir -p "$out/crates/ainigma-artifact-builder"
          ln -s "$src" "$out/crates/ainigma-artifact-builder/assignments"
        ''
      );
      supabaseStateDirectory = "/var/lib/ainigma/supabase";
      supabaseDockerPackages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        (import ./infra/nix/packages/supabase-docker.nix {
          pkgs = stablePackages.${targetSystem};
          inherit supabase;
          stateDirectory = supabaseStateDirectory;
          images = pins.containerImages.supabase;
        }).supabaseDocker
      );
      crateWorkerSpecialArgs = {
        externalAccessWorkerPackageSet = externalAccessWorkerPackageSets.${system};
        ingressWorkerPackage = crateWorkerOutputs.${system}.ingress-worker;
        sandboxWorkerPackage = crateWorkerOutputs.${system}.sandbox-worker;
        artifactBuilderPackage = crateWorkerOutputs.${system}.artifact-builder;
        artifactBuilderSource = artifactBuilderSources.${system};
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
        external-access-worker-local-image = externalAccessWorkerPackageSets.${workerSystem}.streamImage;
        ingress-worker = rustWorkspaces.${workerSystem}.mkWorker "ainigma-ingress-worker" { };
        sandbox-worker = sandboxWorkerPackages.${workerSystem};
      });
      rustChecks = nixpkgs.lib.genAttrs linuxSystems (
        workerSystem:
        rustWorkspaces.${workerSystem}.checks
        // {
          inherit (crateWorkerOutputs.${workerSystem})
            artifact-builder
            ingress-worker
            sandbox-worker
            external-access-worker
            ;
        }
      );
      rustDevShells = nixpkgs.lib.genAttrs developmentSystems (workerSystem: {
        default = rustWorkspaces.${workerSystem}.devShell.overrideAttrs (old: {
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
            unstablePackages.${workerSystem}.fish
            (stablePackages.${workerSystem}.python3.withPackages (pythonPackages: [
              pythonPackages.olefile
              pythonPackages.oletools
            ]))
          ];
          shellHook = (old.shellHook or "") + ''
            if [[ -z "$DATABASE_URL" ]]; then
              export DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres'
            fi
            if [[ -z "$SUPABASE_URL" ]]; then
              export SUPABASE_URL=http://127.0.0.1:54321
            fi
            if [[ -z "$SUPABASE_PUBLISHABLE_KEY" ]]; then
              SUPABASE_STATUS_JSON="$(./node_modules/.bin/supabase status -o json)" || {
                echo "Unable to read local Supabase status; is Supabase running?" >&2
                exit 1
              }
              SUPABASE_PUBLISHABLE_KEY="$(printf '%s\n' "$SUPABASE_STATUS_JSON" | jq -er '.PUBLISHABLE_KEY')" || {
                echo "Local Supabase status did not contain PUBLISHABLE_KEY." >&2
                exit 1
              }
              export SUPABASE_PUBLISHABLE_KEY
            fi
            if [[ $- == *i* ]]; then
              exec fish
            fi
          '';
        });
      });
      cscPoutaModules = [
        ({ modulesPath, ... }: {
          imports = [ "${modulesPath}/../maintainers/scripts/openstack/openstack-image.nix" ];
        })
        ./infra/nix/images/csc-pouta.nix
      ];
      mkDataConfiguration =
        deploymentEnvironment:
        supabaseEnvironmentReady:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = crateWorkerSpecialArgs // {
            inherit deploymentEnvironment supabaseEnvironmentReady;
            podmanComposePackage = podmanComposePackages.${system};
            podmanComposeMinimumVersion = pins.podmanCompose.minimumVersion;
            supabaseDockerPackage = supabaseDockerPackages.${system};
          };
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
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
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-front.nix
          ];
        };
      mkWorkerConfiguration =
        deploymentEnvironment:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = crateWorkerSpecialArgs // {
            inherit deploymentEnvironment;
          };
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-worker.nix
          ];
        };
      nixosConfigurations = {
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
      localFrontNginxPackageSets = nixpkgs.lib.genAttrs linuxSystems (
        localSystem:
        let
          pkgs = stablePackages.${localSystem};
          localConfig = nixpkgs.lib.nixosSystem {
            system = localSystem;
            modules = [
              ./infra/nix/modules/front-nginx.nix
              {
                system.stateVersion = "26.05";
                ainigma.front = {
                  enable = true;
                  mode = "local";
                  siteDomain = "localhost";
                  apiDomain = "localhost";
                  supabaseHost = "supabase_kong_supabase";
                  webHost = "host.docker.internal";
                  challengeIngressEnabled = true;
                  challengeIngressUpstreams = [
                    {
                      host = "host.docker.internal";
                      port = 31338;
                    }
                  ];
                };
              }
            ];
          };
          configFile = localConfig.config.environment.etc."nginx/nginx.conf".source;
          package = pkgs.runCommand "ainigma-front-nginx-local" { } ''
            mkdir -p $out/bin $out/etc/nginx
            ln -s ${localConfig.config.services.nginx.package}/bin/nginx $out/bin/nginx
            cp ${configFile} $out/etc/nginx/nginx.conf
          '';
          imageConfig = {
            Entrypoint = [
              "/bin/nginx"
              "-e"
              "stderr"
              "-c"
              "/etc/nginx/nginx.conf"
            ];
            ExposedPorts = {
              "8080/tcp" = { };
              "8000/tcp" = { };
              "31337/tcp" = { };
            };
            User = "101:101";
          };
          image = mkLayeredImage {
            builder = pkgs.dockerTools.streamLayeredImage;
            name = "ainigma-front";
            contents = [ package ];
            config = imageConfig;
          };
        in
        {
          inherit image package;
        }
      );
    in
    {
      inherit nixosConfigurations;

      lib = {
        localDevelopment.orbstackImage = pins.orbstack.nixosImage;
      };

      nixosModules = {
        challenge-workers = ./infra/nix/modules/challenge-workers.nix;
        challenge-worker-podman-pilot = {
          imports = [
            challengeWorkerModule
            ./infra/nix/profiles/challenge-worker-podman-pilot.nix
          ];
        };
        challenge-worker-podman-local = {
          imports = [
            challengeWorkerModule
            ./infra/nix/profiles/challenge-worker-podman-local.nix
          ];
        };
        # Compatibility names for existing consuming flakes.
        challenge-worker-linux-pilot = self.nixosModules.challenge-worker-podman-pilot;
        challenge-worker-linux-local = self.nixosModules.challenge-worker-podman-local;
      };

      packages = nixpkgs.lib.genAttrs linuxSystems (
        targetSystem:
        crateWorkerOutputs.${targetSystem}
        // {
          web = webPackages.production.${targetSystem};
          web-staging = webPackages.staging.${targetSystem};
          front-nginx-local = localFrontNginxPackageSets.${targetSystem}.package;
          front-nginx-local-image = localFrontNginxPackageSets.${targetSystem}.image;
          supabase-docker = supabaseDockerPackages.${targetSystem};
        }
        // nixpkgs.lib.optionalAttrs (targetSystem == system) {
          front-nginx-config =
            nixosConfigurations.ainigma-front.config.environment.etc."nginx/nginx.conf".source;
          openstack-image = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
          front-image = nixosConfigurations.ainigma-front.config.system.build.openstackImage;
          front-staging-image = nixosConfigurations.ainigma-staging-front.config.system.build.openstackImage;
          ainigma-worker-image = nixosConfigurations.ainigma-worker.config.system.build.openstackImage;
          ainigma-staging-worker-image =
            nixosConfigurations.ainigma-staging-worker.config.system.build.openstackImage;
        }
      );

      checks = rustChecks;

      devShells = rustDevShells;
    };
}
