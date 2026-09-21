{
  pkgs,
  src,
  smolvm,
}:
assert pkgs.stdenv.hostPlatform.isLinux;
let
  name = "ainigma-external-access-worker";
  rustPlatform = pkgs.rustPlatform // {
    buildRustPackage = pkgs.rustPlatform.buildRustPackage.override {
      importCargoLock = pkgs.callPackage "${pkgs.path}/pkgs/build-support/rust/import-cargo-lock.nix" {
        fetchgit = args: pkgs.fetchgit (args // { fetchSubmodules = false; });
      };
    };
  };
  worker = rustPlatform.buildRustPackage {
    pname = name;
    version = "0.1.0";
    inherit src;
    cargoLock = {
      lockFile = "${src}/Cargo.lock";
      outputHashes = {
        # All SmolVM workspace crates resolve from this Git revision.
        "smolvm-${smolvm.version}" = smolvm.cargoHash;
      };
    };
    cargoBuildFlags = [
      "--package"
      name
    ];
    cargoTestFlags = [
      "--package"
      name
    ];
    env.SQLX_OFFLINE = "true";
    nativeCheckInputs = [ pkgs.cacert ];
    preCheck = ''
      export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
    '';
  };
  entrypointFor =
    worker:
    pkgs.writeShellApplication {
      name = "${name}-entrypoint";
      runtimeInputs = [ pkgs.sops ];
      text = ''
        if [ -n "''${SOPS_SECRETS_FILE:-}" ]; then
          # SOPS invokes /bin/sh. Quote each argument for the Bash
          # supplied by binSh, then replace the shell with the worker.
          printf -v command '%q ' ${worker}/bin/${name} "$@"
          sops_args=(exec-env --same-process)
          if [ -n "''${SOPS_EXEC_USER:-}" ]; then
            sops_args+=(--user "$SOPS_EXEC_USER")
          fi
          exec sops "''${sops_args[@]}" "$SOPS_SECRETS_FILE" "exec $command"
        fi
        exec ${worker}/bin/${name} "$@"
      '';
    };
  entrypoint = entrypointFor worker;
  runtime = pkgs.symlinkJoin {
    name = "${name}-runtime";
    paths = [
      worker
      pkgs.cacert
    ];
  };
  image = pkgs.dockerTools.buildLayeredImage {
    inherit name;
    tag = "latest";
    # The entrypoint's closure includes the worker and SOPS.
    # SOPS exec-env also requires an actual /bin/sh in the rootfs.
    contents = [
      entrypoint
      pkgs.dockerTools.binSh
      pkgs.cacert
    ];
    config = {
      Entrypoint = [ "${entrypoint}/bin/${name}-entrypoint" ];
      Cmd = [
        "poll"
        "--watch"
        "--interval-seconds"
        "30"
      ];
      Env = [ "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt" ];
    };
  };
in
{
  package = worker;
  inherit
    entrypoint
    entrypointFor
    image
    runtime
    ;
}
