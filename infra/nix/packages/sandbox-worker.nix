{
  pkgs,
  src,
  smolvm,
}:
assert pkgs.stdenv.hostPlatform.isLinux;
let
  rustPlatform = pkgs.rustPlatform // {
    buildRustPackage = pkgs.rustPlatform.buildRustPackage.override {
      importCargoLock = pkgs.callPackage "${pkgs.path}/pkgs/build-support/rust/import-cargo-lock.nix" {
        fetchgit = args: pkgs.fetchgit (args // { fetchSubmodules = false; });
      };
    };
  };
  runtime = pkgs.callPackage ./smolvm-runtime.nix { inherit smolvm; };
  runtimeTools = [
    pkgs.coreutils
    pkgs.crun
    pkgs.e2fsprogs
    pkgs.gzip
    pkgs.gnutar
    pkgs.jq
    pkgs.podman
    pkgs.util-linux
  ];
in
rustPlatform.buildRustPackage {
  pname = "ainigma-sandbox-worker";
  version = "0.1.0";
  inherit src;
  cargoLock = {
    lockFile = "${src}/Cargo.lock";
    outputHashes = {
      "smolvm-${smolvm.version}" = smolvm.cargoHash;
    };
  };
  cargoBuildFlags = [
    "--package"
    "ainigma-sandbox-worker"
  ];
  cargoTestFlags = [
    "--package"
    "ainigma-sandbox-worker"
  ];
  env.SQLX_OFFLINE = "true";
  nativeBuildInputs = [ pkgs.makeWrapper ];
  postInstall = ''
    wrapProgram $out/bin/ainigma-sandbox-worker \
      --set-default SMOLVM_LIB_DIR ${runtime}/libexec/smolvm/lib \
      --set-default SMOLVM_AGENT_ROOTFS ${runtime}/libexec/smolvm/agent-rootfs \
      --prefix PATH : ${pkgs.lib.makeBinPath runtimeTools}
  '';
}
