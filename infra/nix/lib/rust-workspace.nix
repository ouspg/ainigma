{
  crane,
  pkgs,
  root,
  smolvm,
  nodejs,
}: let
  lib = pkgs.lib;
  craneLib = crane.mkLib pkgs;
  crateVersion = crate:
    (builtins.fromTOML (builtins.readFile (root + "/crates/${crate}/Cargo.toml"))).package.version;

  # Everything a worker build may read: workspace manifests, the lock file, the
  # offline sqlx data, test fixtures and crate sources. Changes outside this set cannot
  # invalidate a Rust derivation.
  rustSource = lib.fileset.toSource {
    root = root;
    fileset = lib.fileset.unions [
      (lib.fileset.difference
        (craneLib.fileset.commonCargoSources root)
        (root + "/crates/ainigma"))
      (root + "/.sqlx")
      (root + "/crates/ainigma-external-access-worker/src/tests/fixtures/platform.json")
    ];
  };

  lock = builtins.fromTOML (builtins.readFile (root + "/Cargo.lock"));
  smolvmSource =
    (lib.findFirst (
        package: package.name == "smolvm" && package.version == smolvm.version
      ) (throw "Cargo.lock does not lock smolvm ${smolvm.version}")
      lock.package).source;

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

  vendoredDeps = craneLib.vendorCargoDeps {
    src = rustSource;
    outputHashes."${smolvmSource}" = smolvm.cargoHash;
    overrideVendorGitCheckout = _: drv:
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
    cargoExtraArgs = "--locked";
    strictDeps = true;
  };

  dependencyArgs =
    commonArgs
    // {
      cargoExtraArgs = "--locked --workspace";
    };
  dependencies = craneLib.buildDepsOnly dependencyArgs;

  pinnedRustc =
    (builtins.fromTOML (builtins.readFile (root + "/rust-toolchain.toml"))).toolchain.channel;
in {
  mkWorker = crate: extraArgs:
    craneLib.buildPackage (
      commonArgs
      // {
        cargoArtifacts = dependencies;
        cargoExtraArgs = "--locked --package ${crate}";
        pname = crate;
        version = crateVersion crate;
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
        cargoExtraArgs = "--locked --workspace --all-features";
        cargoClippyExtraArgs = "--all-targets";
      }
    );

    rust-toolchain = pkgs.runCommand "rust-toolchain-pin" {} ''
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
      pkgs.${nodejs}
      pkgs.rustfmt
    ];
    shellHook = ''
      export CARGO_TARGET_DIR="''${CARGO_TARGET_DIR:-$HOME/.cache/ainigma/cargo-target}"
      export PATH="$PWD/node_modules/.bin:$PATH"
    '';
  };
}
