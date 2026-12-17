{
  crane,
  pkgs,
  root,
  nodejs,
}: let
  lib = pkgs.lib;
  craneLib = crane.mkLib pkgs;
  crateVersion = crate:
    (builtins.fromTOML (builtins.readFile (root + "/crates/${crate}/Cargo.toml"))).package.version;

  rangeChatGuide = root + "/cyber-range/client/src/chat-guide.json";
  rangeHttpTrace = lib.fileset.unions [
    (root + "/crates/range-http-trace.rs")
    (root + "/cyber-range/client/src/http-trace-policy.json")
  ];
  artifactBuilderTestInputs = lib.fileset.unions [
    (root + "/tracks/software-hardware-security/track.toml")
    (root + "/crates/ainigma-artifact-builder/src/snapshots/ainigma_artifact_builder__contract__tests__repository_track_contract_snapshot.snap")
  ];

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
      artifactBuilderTestInputs
      rangeChatGuide
      rangeHttpTrace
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
      ++ lib.optional (builtins.elem crate [ "ainigma-artifact-builder" "ainigma-sandbox-worker" ])
        (crateSources "ainigma-task-service")
      ++ lib.optional (crate == "ainigma-artifact-builder") artifactBuilderTestInputs
      ++ lib.optional (crate == "ainigma-range-api") rangeChatGuide
      ++ lib.optional (builtins.elem crate [ "ainigma-range-api" "ainigma-range-proxy" ]) rangeHttpTrace
      ++ lib.optional (crate == "ainigma-sandbox-worker")
        (crateSources "ainigma-ingress-worker")
      ++ lib.optional (crate == "ainigma-external-access-worker")
        (root + "/.sqlx")
      ++ lib.optional (crate == "ainigma-external-access-worker")
        (root + "/crates/ainigma-external-access-worker/src/tests/fixtures/platform.json")
    );
  };

  # Keyed by manifests, lock file and toolchain only. Every derivation below shares
  # this one dependency build, and editing crate sources never invalidates it.
  commonArgs = {
    src = rustSource;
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

  # Keep the interactive wrapper out of Crane's hermetic derivations.
  rustCache = "$HOME/.cache/ainigma/rust";
  # Compose gets the same compiler, linker and build tools as the dev shell.
  # Supply the exact Nix closure as read-only mounts, never the whole store.
  builderTools = [ pkgs.cargo pkgs.rustc pkgs.stdenv.cc pkgs.gnumake pkgs.perl pkgs.inotify-tools ];
  builderClosure = pkgs.closureInfo { rootPaths = builderTools; };
  builderCompose = pkgs.runCommand "ainigma-rust-compose.json" {} ''
    ${pkgs.jq}/bin/jq -Rn --arg path "${lib.makeBinPath builderTools}:/usr/bin:/bin" '
      {
        environment:{PATH:$path},
        volumes:[inputs | . + ":" + . + ":ro"]
      } as $tools | {services:{build:$tools,watch:$tools}}
    ' < ${builderClosure}/store-paths > "$out"
  '';
  managedCargo = pkgs.writeShellScriptBin "cargo" ''
    exec python3 -I "''${AINIGMA_CARGO_POLICY:?enter nix develop from the workspace}" \
      "${rustCache}" ${pkgs.cargo}/bin/cargo "$@"
  '';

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
        nativeCheckInputs = lib.optional (crate == "ainigma-artifact-builder") pkgs.gitMinimal;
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
      export AINIGMA_CARGO_POLICY="$(git rev-parse --show-toplevel 2>/dev/null || pwd)/infra/dev/cargo-cache.py"
      export AINIGMA_RUST_CACHE="${rustCache}"
      export CARGO_TARGET_DIR="$AINIGMA_RUST_CACHE/target"
      export CARGO_HOME="$AINIGMA_RUST_CACHE/cargo"
      export CARGO_PROFILE_DEV_DEBUG=line-tables-only
      export PATH="${managedCargo}/bin:''${AINIGMA_CARGO_POLICY%/*}/bin:$PWD/node_modules/.bin:$PATH"
    '' + lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      export AINIGMA_RUST_COMPOSE=${builderCompose}
      export AINIGMA_RUST_LIBC=${pkgs.stdenv.cc.libc}
      export AINIGMA_RUST_CC_LIB=${pkgs.stdenv.cc.cc.lib}
      export AINIGMA_RUST_LIBGCC=${pkgs.stdenv.cc.cc.libgcc}
    '';
  };
}
