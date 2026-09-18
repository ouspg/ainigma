{
  description = "Ainigma NixOS images, hosts, and worker packages";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Change this release tag explicitly; the flake lock keeps it immutable.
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
      supabase,
      sops-nix,
      ...
    }:
    let
      system = "x86_64-linux";
      workerSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      workerSource = nixpkgs.lib.fileset.toSource {
        root = ./.;
        fileset = nixpkgs.lib.fileset.unions [
          ./Cargo.toml
          ./Cargo.lock
          ./.sqlx
          ./crates/ainigma-external-access-worker
          (nixpkgs.lib.fileset.fileFilter (file: file.name == "Cargo.toml") ./crates)
          ./crates/ainigma/src
          ./crates/ainigma-provision-vm-worker/src
        ];
      };
      workerPackageSets = nixpkgs.lib.genAttrs workerSystems (
        workerSystem:
        import ./infra/nix/packages/external-access-worker.nix {
          pkgs = import nixpkgs { system = workerSystem; };
          src = workerSource;
        }
      );
      workerOutputs = nixpkgs.lib.genAttrs workerSystems (workerSystem: {
        external-access-worker = workerPackageSets.${workerSystem}.worker;
        external-access-worker-image = workerPackageSets.${workerSystem}.image;
        default = workerPackageSets.${workerSystem}.image;
      });
      # Local (aarch64-darwin) verification build of the patched Supabase
      # docker tree; the service itself uses the x86_64-linux build.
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
          specialArgs = {
            inherit supabase;
            workerPackageSet = workerPackageSets.${system};
          };
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-data.nix
          ];
        };

        ainigma-front = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = cscPoutaModules ++ [
            sops-nix.nixosModules.sops
            ./infra/nix/hosts/ainigma-front.nix
          ];
        };
      };
    in
    {
      inherit nixosConfigurations;

      packages = workerOutputs // {
        aarch64-darwin = {
          supabase-docker = darwinSupabaseDocker.supabaseDocker;
          default = darwinSupabaseDocker.supabaseDocker;
        };
        ${system} = workerOutputs.${system} // {
          openstack-image = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
          front-image = nixosConfigurations.ainigma-front.config.system.build.openstackImage;
          default = nixosConfigurations.csc-pouta-image.config.system.build.openstackImage;
        };
      };
    };
}
