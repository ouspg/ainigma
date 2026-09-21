{
  crane,
  pkgs,
  root,
  smolvm,
}:
let
  lib = pkgs.lib;

  # Everything a worker build may read: workspace manifests, the lock file, the
  # offline sqlx data and the crate sources. Changes outside this set cannot
  # invalidate a Rust derivation.
  rustSource = lib.fileset.toSource {
    root = root;
    fileset = lib.fileset.unions [
      (root + "/Cargo.toml")
      (root + "/Cargo.lock")
      (root + "/.sqlx")
      (root + "/crates/ainigma-external-access-worker")
      (lib.fileset.fileFilter (file: file.name == "Cargo.toml") (root + "/crates"))
      (root + "/crates/ainigma/src")
      (root + "/crates/ainigma-ingress-worker/src")
      (root + "/crates/ainigma-sandbox-worker/src")
    ];
  };

  lock = builtins.fromTOML (builtins.readFile (rustSource + "/Cargo.lock"));
  smolvmSource =
    (lib.findFirst (
      package: package.name == "smolvm" && package.version == smolvm.version
    ) (throw "Cargo.lock does not lock smolvm ${smolvm.version}") lock.package).source;

  # Cargo.lock spells git sources as `git+<url>?<query>#<revision>`.
  smolvmLocked = lib.removePrefix "git+" smolvmSource;
  smolvmRevision = lib.last (lib.splitString "#" smolvmLocked);
  smolvmUrl = lib.head (lib.splitString "?" (lib.head (lib.splitString "#" smolvmLocked)));

  # smolvm declares its submodules with SSH remotes, which this build cannot fetch.
  # Its crates compile from the submodule-free checkout, so vendor that same tree.
  smolvmCheckout = pkgs.fetchgit {
    url = smolvmUrl;
    rev = smolvmRevision;
    hash = smolvm.cargoHash;
    fetchSubmodules = false;
  };

  craneLib = crane.mkLib pkgs;

  vendoredDeps = craneLib.vendorCargoDeps {
    src = rustSource;
    outputHashes."${smolvmSource}" = smolvm.cargoHash;
    overrideVendorGitCheckout =
      _: drv:
      drv.overrideAttrs (_: {
        src = smolvmCheckout;
      });
  };

  # Keyed by manifests, lock file and toolchain only. Every derivation below shares
  # this one dependency build, and editing crate sources never invalidates it.
  commonArgs = {
    src = rustSource;
    cargoVendorDir = vendoredDeps;
    env.SQLX_OFFLINE = "true";
    cargoProfile = "release";
    cargoExtraArgs = "--locked";
  };

  dependencies = craneLib.buildDepsOnly commonArgs;

  pinnedRustc =
    (builtins.fromTOML (builtins.readFile (root + "/rust-toolchain.toml"))).toolchain.channel;
in
{
  mkWorker =
    crate: extraArgs:
    craneLib.buildPackage (
      commonArgs
      // {
        cargoArtifacts = dependencies;
        cargoExtraArgs = "--locked --package ${crate}";
        cargoToml = rustSource + "/crates/${crate}/Cargo.toml";
      }
      // extraArgs
    );

  checks = {
    fmt = craneLib.cargoFmt {
      src = rustSource;
      cargoExtraArgs = "--all";
    };

    clippy = craneLib.cargoClippy (
      commonArgs
      // {
        cargoArtifacts = dependencies;
        cargoExtraArgs = "--locked --all-features --package ainigma-external-access-worker --package ainigma-ingress-worker --package ainigma-sandbox-worker";
      }
    );

    rust-toolchain = pkgs.runCommand "rust-toolchain-pin" { } ''
      if [ "${pinnedRustc}" != "${pkgs.rustc.version}" ]; then
        echo "rust-toolchain.toml pins ${pinnedRustc} but nixpkgs provides ${pkgs.rustc.version}" >&2
        exit 1
      fi
      touch $out
    '';
  };

  devShell = craneLib.devShell {
    packages = [
      pkgs.clippy
      pkgs.rustfmt
    ];
    shellHook = ''
      export CARGO_TARGET_DIR="''${CARGO_TARGET_DIR:-$HOME/.cache/ainigma/cargo-target}"
    '';
  };
}
