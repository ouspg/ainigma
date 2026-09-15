{
  description = "OCI image for the Ainigma external access worker";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    ainigma-local = {
      url = "path:../../..";
      flake = false;
    };
  };

  outputs = {
    nixpkgs,
    ainigma-local,
    ...
  }: {
    packages = nixpkgs.lib.genAttrs ["x86_64-linux" "aarch64-linux"] (
      system: let
        pkgs = import nixpkgs {inherit system;};
        name = "ainigma-external-access-worker";
        # Flake inputs are already materialized store paths. Reusing the input
        # directly keeps Cargo.lock valid when this flake is consumed by the
        # NixOS flake as well as when it is built standalone.
        src = ainigma-local;
        worker = pkgs.rustPlatform.buildRustPackage {
          pname = name;
          version = "0.1.0";
          inherit src;
          cargoLock.lockFile = "${ainigma-local}/Cargo.lock";
          cargoBuildFlags = ["--package" name];
          cargoTestFlags = ["--package" name];
        };
        entrypoint = pkgs.writeShellApplication {
          name = "${name}-entrypoint";
          runtimeInputs = [pkgs.sops];
          text = ''
            if [ -n "''${SOPS_SECRETS_FILE:-}" ]; then
              # SOPS invokes /bin/sh. Quote each argument for the Bash
              # supplied by binSh, then replace the shell with the worker.
              printf -v command '%q ' ${worker}/bin/${name} "$@"
              exec sops exec-env --same-process "$SOPS_SECRETS_FILE" "exec $command"
            fi
            exec ${worker}/bin/${name} "$@"
          '';
        };
        image = pkgs.dockerTools.buildLayeredImage {
          inherit name;
          tag = "latest";
          # The entrypoint's closure includes the worker and SOPS.
          # SOPS exec-env also requires an actual /bin/sh in the rootfs.
          contents = [entrypoint pkgs.dockerTools.binSh pkgs.cacert];
          config = {
            Entrypoint = ["${entrypoint}/bin/${name}-entrypoint"];
            Cmd = ["poll" "--watch" "--interval-seconds" "30"];
            Env = ["SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
          };
        };
      in {
        inherit worker image;
        default = image;
      }
    );
  };
}
