{
  crane,
  pkgs,
  root,
  nodejs,
}: let
  lib = pkgs.lib;
  # Select the linker before Crane builds dependencies so workers and Clippy
  # reuse the same Cargo fingerprints in CI and on the NixOS builder.
  craneLib = (crane.mkLib pkgs).overrideScope (_: _: lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
    stdenvSelector = p: p.stdenvAdapters.useMoldLinker p.stdenv;
  });
  packageInfo = member: (builtins.fromTOML (builtins.readFile (root + "/${member}/Cargo.toml"))).package;

  executionPolicy = root + "/cyber-range/client/src/execution-policy.json";
  rangeApiInputs = lib.fileset.unions [
    executionPolicy
    (root + "/cyber-range/client/src/chat-guide.json")
    (root + "/apps/range-web/src/lib/pricing/rate-card.json")
  ];
  rangeHttpTrace = lib.fileset.unions [
    (root + "/crates/range-http-trace.rs")
    (root + "/cyber-range/client/src/http-trace-policy.json")
  ];
  artifactBuilderInputs = lib.fileset.unions [
    executionPolicy
    (root + "/tracks/software-hardware-security/track.toml")
    (root + "/crates/ainigma-artifact-builder/src/snapshots/ainigma_artifact_builder__contract__tests__repository_track_contract_snapshot.snap")
  ];
  externalAccessInputs = lib.fileset.unions [
    (root + "/.sqlx")
    (root + "/crates/ainigma-external-access-worker/src/tests/fixtures/platform.json")
  ];

  # Cargo loads every explicitly listed workspace member's manifest even when
  # building one package. Keep those manifests, but only the selected package's
  # sources (and its local path dependencies) in each final worker build.
  workspaceMembers =
    (builtins.fromTOML (builtins.readFile (root + "/Cargo.toml"))).workspace.members;
  workspaceManifests = lib.fileset.unions (
    [ (root + "/Cargo.toml") (root + "/Cargo.lock") ]
    ++ map (member: root + "/${member}/Cargo.toml") workspaceMembers
  );
  memberSources = member:
    let
      crateRoot = root + "/${member}";
      sources = craneLib.fileset.rust crateRoot;
    in
      if member == "crates/ainigma-artifact-builder" then
        lib.fileset.difference sources (lib.fileset.maybeMissing (crateRoot + "/assignments"))
      else
        sources;
  rustSource = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions (
      [ workspaceManifests externalAccessInputs artifactBuilderInputs rangeApiInputs rangeHttpTrace ]
      ++ map memberSources workspaceMembers
    );
  };

  ingressSrc = root + "/crates/ainigma-ingress-worker/src";
  ingressLibrary = lib.fileset.difference
    (craneLib.fileset.rust ingressSrc)
    (ingressSrc + "/main.rs");
  rangeSrc = root + "/crates/ainigma-range-api/src";
  gatewaySource = rangeSrc + "/gateway.rs";
  binarySources = worker:
    let
      sources = memberSources "crates/${worker}";
    in
      if worker == "ainigma-range-gateway" then
        lib.fileset.unions [ gatewaySource (rangeSrc + "/lib.rs") (rangeSrc + "/policy.rs") executionPolicy ]
      else if worker == "ainigma-range-api" then
        lib.fileset.difference sources gatewaySource
      else
        sources;
  workerSource = worker: lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions (
      [ workspaceManifests (binarySources worker) ]
      ++ lib.optional (builtins.elem worker [ "ainigma-artifact-builder" "ainigma-sandbox-worker" ])
        (craneLib.fileset.rust (root + "/crates/ainigma-task-service/src"))
      ++ lib.optional (worker == "ainigma-artifact-builder") artifactBuilderInputs
      ++ lib.optional (worker == "ainigma-range-api") rangeApiInputs
      ++ lib.optional (builtins.elem worker [ "ainigma-range-api" "ainigma-range-proxy" ]) rangeHttpTrace
      ++ lib.optionals (worker == "ainigma-sandbox-worker") [ ingressLibrary executionPolicy ]
      ++ lib.optional (worker == "ainigma-external-access-worker") externalAccessInputs
    );
  };

  # Keyed by manifests, lock file and toolchain only. Every derivation below shares
  # this one dependency build, and editing crate sources never invalidates it.
  commonArgs = {
    src = rustSource;
    cargoVendorDir = craneLib.vendorCargoDeps { cargoLock = root + "/Cargo.lock"; };
    env.SQLX_OFFLINE = "true";
    cargoExtraArgs = "--locked";
    strictDeps = true;
  };

  # Clippy checks the whole workspace, but a release builds one package at a
  # time. Cargo unifies features across selected packages. Cache both sets of
  # fingerprints in the same target directory, including test dependencies.
  packages = lib.escapeShellArgs (map (member: (packageInfo member).name) workspaceMembers);
  dependencies = craneLib.buildDepsOnly (commonArgs // {
    buildPhaseCargoCommand = ''
      cargoWithProfile check --locked --workspace --all-features --all-targets
      for package in ${packages}; do
        cargoWithProfile build --locked --package "$package"
      done
    '';
    checkPhaseCargoCommand = ''
      for package in ${packages}; do
        cargoWithProfile test --locked --package "$package" --no-run
      done
    '';
  });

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

  pinnedRustc =
    (builtins.fromTOML (builtins.readFile (root + "/rust-toolchain.toml"))).toolchain.channel;
in {
  inherit dependencies;
  linker = (craneLib.stdenvSelector pkgs).cc;

  mkWorker = worker: extraArgs:
    let
      crate = if worker == "ainigma-range-gateway" then "ainigma-range-api" else worker;
      splitRange = crate == "ainigma-range-api";
      otherBin = if worker == crate then "gateway.rs" else "main.rs";
    in
    craneLib.buildPackage (
      commonArgs
      // {
        src = workerSource worker;
        cargoArtifacts = dependencies;
        # Cargo validates unrelated members' targets, including examples. Reuse
        # Crane's generated entrypoints, preserving real library dependencies.
        # Never supply a placeholder for the binary being built.
        postPatch = ''
          rsync -r --ignore-existing --exclude='/${crate}/' \
            --include='*/' --include='*.rs' --exclude='*' \
            ${dependencies.src}/crates/ crates/
        '' + lib.optionalString splitRange ''
          cp ${dependencies.src}/crates/${crate}/src/${otherBin} crates/${crate}/src/
        '';
        cargoExtraArgs = "--locked --package ${crate}" + lib.optionalString splitRange " --bin ${worker}";
        cargoTestExtraArgs = lib.optionalString (worker == "ainigma-range-api") "--lib";
        nativeCheckInputs = lib.optional (crate == "ainigma-artifact-builder") pkgs.gitMinimal;
        pname = worker;
        version = (packageInfo "crates/${crate}").version;
      }
      // extraArgs
      // {
        # Inspect the installed ELF before the sandbox worker wraps its binary.
        postInstall = lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
          if ! readelf -p .comment "$out/bin/${worker}" | grep -F 'mold '; then
            echo "Expected ${worker} to be linked with mold" >&2
            exit 1
          fi
        '' + (extraArgs.postInstall or "");
      }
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
        # No package consumes Clippy's target directory.
        doInstallCargoArtifacts = false;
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
      export AINIGMA_DEV_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
      export AINIGMA_CARGO=${pkgs.cargo}/bin/cargo
      export AINIGMA_RUST_CACHE="${rustCache}"
      export CARGO_TARGET_DIR="$AINIGMA_RUST_CACHE/target"
      export CARGO_HOME="$AINIGMA_RUST_CACHE/cargo"
      export CARGO_PROFILE_DEV_DEBUG=line-tables-only
      export PATH="$AINIGMA_DEV_ROOT/infra/dev/bin:$AINIGMA_DEV_ROOT/node_modules/.bin:$PATH"
    '' + lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      export AINIGMA_RUST_COMPOSE=${builderCompose}
      export AINIGMA_RUST_LIBC=${pkgs.stdenv.cc.libc}
      export AINIGMA_RUST_CC_LIB=${pkgs.stdenv.cc.cc.lib}
      export AINIGMA_RUST_LIBGCC=${pkgs.stdenv.cc.cc.libgcc}
    '';
  };
}
