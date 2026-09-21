{
  pkgs,
  src,
  smolvm,
}:
let
  rustPlatform = pkgs.rustPlatform // {
    buildRustPackage = pkgs.rustPlatform.buildRustPackage.override {
      importCargoLock = pkgs.callPackage "${pkgs.path}/pkgs/build-support/rust/import-cargo-lock.nix" {
        fetchgit = args: pkgs.fetchgit (args // { fetchSubmodules = false; });
      };
    };
  };
in
rustPlatform.buildRustPackage {
  pname = "ainigma-ingress-worker";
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
    "ainigma-ingress-worker"
  ];
  cargoTestFlags = [
    "--package"
    "ainigma-ingress-worker"
  ];
  env.SQLX_OFFLINE = "true";
}
