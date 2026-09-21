{
  description = "Ainigma NixOS images, hosts, and worker packages";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    # Change this release tag explicitly; the flake lock keeps it immutable.
    crane.url = "github:ipetkov/crane/v0.24.0";
    supabase = {
      url = "github:supabase/supabase?ref=self-hosted%2Fv0.8.1";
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
      linuxWorkerSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      stagingPublicSettings = import ./infra/nix/supabase-public.nix "staging";
      pins = {
        smolvm = {
          version = "1.16.1";
          cargoHash = "sha256-1iLHpN1lBSyfRFtcbdLB3ueJQVFE7lk05/lN0yd2gKQ=";
          releaseHashes = {
            x86_64-linux = "sha256-5J5buubWWwOezx2LI20g53Qnt7/RMZB7J6CBn83qP+0=";
            aarch64-linux = "sha256-B4lak4hIffzOjZ/zO0sKLtBPlrcVTpbuOjzUbuuHy54=";
          };
        };
        web = {
          version = "0.0.1";
          nodejs = "nodejs_24";
          npmVersion = "12.0.0";
          npmHash = "sha256-6BCvOXUlz+b9wLKZvXSGlHROaiH7R2iVp+yDCaOe/O0=";
          # Recompute it from package-lock.json when the dependency graph changes:
          #   NPM_FETCHER_VERSION=2 nix shell --impure --no-write-lock-file \
          #     --expr '(builtins.getFlake (toString ./.)).inputs.nixpkgs.legacyPackages.aarch64-darwin.prefetch-npm-deps' \
          #     -c prefetch-npm-deps package-lock.json
          # The fetcher version must match `npmDepsFetcherVersion` in
          # infra/nix/packages/web.nix, and one hash serves every system because
          # the v2 cache holds the dependencies of all platforms.
          npmDepsHash = "sha256-QzC1ZZ9Xu+H737amwZ+mrnwCXL/mSi9EtTIx63XiAds=";
        };
      };
      webEnvOr =
        name: fallback:
        let
          value = builtins.getEnv name;
        in
        if value == "" then fallback else value;
      webPackageSets = nixpkgs.lib.genAttrs linuxWorkerSystems (
        webSystem:
        import ./infra/nix/packages/web.nix {
          pkgs = import nixpkgs { system = webSystem; };
          src = ./.;
          inherit (pins.web)
            version
            nodejs
            npmVersion
            npmHash
            npmDepsHash
            ;
          publicAuthMode = webEnvOr "PUBLIC_AUTH_MODE" "github";
          publicFeatureFinnish = webEnvOr "PUBLIC_FEATURE_FINNISH" "false";
          publicSupabaseUrl = webEnvOr "PUBLIC_SUPABASE_URL" "https://api.staging.ainigma.ouspg.org";
          publicSupabasePublishableKey = webEnvOr "PUBLIC_SUPABASE_PUBLISHABLE_KEY" stagingPublicSettings.publicSupabasePublishableKey;
        }
      );
      rustWorkspaces = nixpkgs.lib.genAttrs linuxWorkerSystems (
        workerSystem:
        import ./infra/nix/lib/rust-workspace.nix {
          inherit crane;
          pkgs = import nixpkgs-unstable { system = workerSystem; };
          root = ./.;
          inherit (pins) smolvm;
        }
      );
      darwinRustWorkspace = import ./infra/nix/lib/rust-workspace.nix {
        inherit crane;
        pkgs = import nixpkgs-unstable { system = "aarch64-darwin"; };
        root = ./.;
        inherit (pins) smolvm;
      };
      externalAccessWorkerPackageSets = nixpkgs.lib.genAttrs linuxWorkerSystems (
        workerSystem:
        import ./infra/nix/packages/external-access-worker.nix {
          inherit (rustWorkspaces.${workerSystem}) mkWorker;
          pkgs = import nixpkgs { system = workerSystem; };
          inherit (pins) smolvm;
        }
      );
      sandboxWorkerPackages = nixpkgs.lib.genAttrs linuxWorkerSystems (
        workerSystem:
        import ./infra/nix/packages/sandbox-worker.nix {
          inherit (rustWorkspaces.${workerSystem}) mkWorker;
          pkgs = import nixpkgs { system = workerSystem; };
          inherit (pins) smolvm;
        }
      );
      crateWorkerSpecialArgs = {
        externalAccessWorkerPackageSet = externalAccessWorkerPackageSets.${system};
        ingressWorkerPackage = crateWorkerOutputs.${system}.ingress-worker;
        sandboxWorkerPackage = crateWorkerOutputs.${system}.sandbox-worker;
      };
      challengeWorkerModule = {
        imports = [
          sops-nix.nixosModules.sops
          ./infra/nix/modules/sops.nix
          ./infra/nix/modules/challenge-workers.nix
        ];
        ainigma.challengeWorkers = {
          ingressPackage = crateWorkerSpecialArgs.ingressWorkerPackage;
          sandboxWorkerPackage = crateWorkerSpecialArgs.sandboxWorkerPackage;
        };
      };
      crateWorkerOutputs = nixpkgs.lib.genAttrs linuxWorkerSystems (workerSystem: {
        external-access-worker = externalAccessWorkerPackageSets.${workerSystem}.package;
        external-access-worker-image = externalAccessWorkerPackageSets.${workerSystem}.image;
        external-access-worker-runtime = externalAccessWorkerPackageSets.${workerSystem}.runtime;
        ingress-worker = rustWorkspaces.${workerSystem}.mkWorker "ainigma-ingress-worker" { };
        sandbox-worker = sandboxWorkerPackages.${workerSystem};
        default = externalAccessWorkerPackageSets.${workerSystem}.image;
      });
      rustChecks = nixpkgs.lib.genAttrs linuxWorkerSystems (
        workerSystem:
        rustWorkspaces.${workerSystem}.checks
        // {
          inherit (crateWorkerOutputs.${workerSystem}) ingress-worker sandbox-worker external-access-worker;
        }
      );
      rustDevShells = nixpkgs.lib.genAttrs linuxWorkerSystems (workerSystem: {
        default = rustWorkspaces.${workerSystem}.devShell;
      });
      darwinSupabaseDocker = import ./infra/nix/packages/supabase-docker.nix {
        pkgs = import nixpkgs { system = "aarch64-darwin"; };
        inherit supabase;
        stateDirectory = "/var/lib/ainigma/supabase";
      };
      cscPoutaModules = [
        (
          { modulesPath, ... }:
          {
            imports = [ "${modulesPath}/../maintainers/scripts/openstack/openstack-image.nix" ];
          }
        )
        ./infra/nix/images/csc-pouta.nix
      ];
      nixosConfigurations = {
        csc-pouta-image = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = cscPoutaModules;
        };

        ainigma-data = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = crateWorkerSpecialArgs // {
            inherit supabase;
          };
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-data.nix
          ];
        };

        ainigma-front = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit pins; };
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-front.nix
          ];
        };

        ainigma-worker = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = crateWorkerSpecialArgs;
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-worker.nix
          ];
        };
      };
      localFrontNginxPackages = nixpkgs.lib.genAttrs linuxWorkerSystems (
        localSystem:
        let
          pkgs = import nixpkgs { system = localSystem; };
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
                  challengeIngressEnabled = true;
                  challengeIngressUpstreams = [
                    {
                      host = "host.docker.internal";
                      port = 31338;
                    }
                    {
                      host = "dummy-ingress";
                      port = 31338;
                      backup = true;
                    }
                  ];
                };
              }
            ];
          };
          configFile = localConfig.config.environment.etc."nginx/nginx.conf".source;
        in
        pkgs.runCommand "ainigma-front-nginx-local" { } ''
          mkdir -p $out/bin $out/etc/nginx
          ln -s ${localConfig.config.services.nginx.package}/bin/nginx $out/bin/nginx
          cp ${configFile} $out/etc/nginx/nginx.conf
        ''
      );
    in
    {
      inherit nixosConfigurations;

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

      packages = crateWorkerOutputs // {
        aarch64-darwin = {
          supabase-docker = darwinSupabaseDocker.supabaseDocker;
          default = darwinSupabaseDocker.supabaseDocker;
        };
        ${system} = crateWorkerOutputs.${system} // {
          web = webPackageSets.${system}.package;
          front-nginx-local = localFrontNginxPackages.${system};
          front-nginx-config =
            nixosConfigurations.ainigma-front.config.environment.etc."nginx/nginx.conf".source;
          openstack-image = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
          front-image = nixosConfigurations.ainigma-front.config.system.build.openstackImage;
          ainigma-worker-image = nixosConfigurations.ainigma-worker.config.system.build.openstackImage;
          default = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
        };
        "aarch64-linux" = crateWorkerOutputs."aarch64-linux" // {
          web = webPackageSets."aarch64-linux".package;
          front-nginx-local = localFrontNginxPackages."aarch64-linux";
        };
      };

      checks = rustChecks // {
        aarch64-darwin = {
          inherit (darwinRustWorkspace.checks) fmt rust-toolchain;
        };
      };

      devShells = rustDevShells // {
        aarch64-darwin = {
          default = darwinRustWorkspace.devShell;
        };
      };
    };
}
