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

  # Workspace-wide source for the shared dependency build and checks: manifests,
  # lock file, offline sqlx data, test fixtures and crate sources.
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

  # Cargo loads every explicitly listed workspace member's manifest even when
  # building one package. Keep those manifests, but only the selected package's
  # sources (and its local path dependencies) in each final worker build.
  workspaceManifests = lib.fileset.difference
    (craneLib.fileset.cargoTomlAndLock root)
    (root + "/crates/ainigma");
  # Cargo validates every member's declared targets, including examples, even
  # when that member is not selected by --package. Derive their entrypoints from
  # the manifests so adding a target cannot silently break another worker.
  workspaceMembers =
    (builtins.fromTOML (builtins.readFile (root + "/Cargo.toml"))).workspace.members;
  workspaceTargetRoots = lib.fileset.unions (lib.concatMap (member:
    let
      memberRoot = root + "/${member}";
      manifest = builtins.fromTOML (builtins.readFile (memberRoot + "/Cargo.toml"));
      declaredTargets = directory: targets:
        map (target: memberRoot + "/${target.path or "${directory}/${target.name}.rs"}") targets;
    in
      lib.filter builtins.pathExists [
        (memberRoot + "/src/lib.rs")
        (memberRoot + "/src/main.rs")
      ]
      ++ lib.optional (manifest ? lib && manifest.lib ? path)
        (memberRoot + "/${manifest.lib.path}")
      ++ declaredTargets "src/bin" (manifest.bin or [])
      ++ declaredTargets "examples" (manifest.example or [])
      ++ declaredTargets "tests" (manifest.test or [])
      ++ declaredTargets "benches" (manifest.bench or [])
  ) workspaceMembers);
  crateSources = crate:
    let
      crateRoot = root + "/crates/${crate}";
      sources = craneLib.fileset.commonCargoSources crateRoot;
    in
      if crate == "ainigma-artifact-builder" then
        lib.fileset.difference sources (lib.fileset.maybeMissing (crateRoot + "/assignments"))
      else
        sources;
  workerSource = crate: lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions (
      [ workspaceManifests workspaceTargetRoots (crateSources crate) ]
      ++ lib.optional (crate == "ainigma-sandbox-worker")
        (crateSources "ainigma-ingress-worker")
      ++ lib.optional (crate == "ainigma-external-access-worker")
        (root + "/.sqlx")
      ++ lib.optional (crate == "ainigma-external-access-worker")
        (root + "/crates/ainigma-external-access-worker/src/tests/fixtures/platform.json")
    );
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
        src = workerSource crate;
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
