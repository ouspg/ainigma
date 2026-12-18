{
  pkgs,
  src,
  nodejs,
  npm,
  npmDepsHash,
  proxy,
}:
let
  app = "packages/range-evaluation-runner";
  manifest = builtins.fromJSON (builtins.readFile (src + "/${app}/package.json"));
  workspace = import ./npm-workspace.nix {
    inherit pkgs src npmDepsHash;
  };
  node = pkgs.${nodejs};
  nodeMajor = pkgs.lib.versions.major node.version;
  runtime = pkgs."nodejs-slim_${nodeMajor}";
  imageLabels = {
    "io.ainigma.runner.image" = "v1";
  };

  range-runner-deps = workspace.installDependencies {
    inherit app npm;
    pname = "ainigma-range-runner-deps";
    inherit (manifest) version;
    nodejs = node;
    extraInstallFlags = [ "--omit=dev" ];
  };

  source =
    let
      # Test changes alone must not restart the runner on a new release.
      sources = pkgs.lib.fileset.fileFilter (file: !(file.hasExt "test.ts"));
    in
    pkgs.lib.fileset.toSource {
      root = src;
      fileset = pkgs.lib.fileset.unions [
        (sources (src + "/${app}/src"))
        (sources (src + "/cyber-range/client/src"))
      ];
    };

  range-runner = pkgs.stdenvNoCC.mkDerivation {
    pname = "ainigma-range-runner";
    inherit (manifest) version;
    src = range-runner-deps;
    nativeBuildInputs = [
      pkgs.esbuild
      pkgs.makeWrapper
    ];
    allowedReferences = [
      "out"
      runtime
      pkgs.runtimeShellPackage
    ];
    buildPhase = ''
      cp -R --no-preserve=mode ${source}/. .
      # Podman mounts the entry's whole directory. Give it only the standalone
      # harness, with no symlinks to host dependencies or trusted runner code.
      esbuild runner=${app}/src/runner-cli.ts harness/custom-harness=${app}/src/custom-harness.ts \
        --bundle --platform=node --format=esm --target=node${nodeMajor} \
        --outdir=dist --out-extension:.js=.mjs
    '';
    installPhase = ''
      mkdir -p "$out/bin"
      mv dist "$out/libexec"
      makeWrapper ${runtime}/bin/node "$out/bin/ainigma-range-runner" \
        --add-flags "$out/libexec/runner.mjs" \
        --add-flags "--harness-entry ainigma-acp-v2=$out/libexec/harness/custom-harness.mjs"
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      "$out/bin/ainigma-range-runner" --probe ainigma-acp-v2
    '';
  };

  # Leaving tag unset gives each image a tag derived from its Nix inputs.
  # Container root maps to the unprivileged runner on the rootless Podman host.
  range-harness-image = pkgs.dockerTools.buildImage {
    name = "localhost/ainigma-range-harness";
    copyToRoot = pkgs.buildEnv {
      name = "ainigma-range-harness-tools";
      paths = [
        runtime
        pkgs.bash
        pkgs.coreutils
        pkgs.diffutils
        pkgs.findutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
        pkgs.dockerTools.usrBinEnv
      ];
      pathsToLink = [
        "/bin"
        "/usr/bin"
      ];
    };
    config.Env = [ "PATH=/bin:/usr/bin" ];
    config.Labels = imageLabels;
  };
  range-proxy-image = pkgs.dockerTools.buildImage {
    name = "localhost/ainigma-range-proxy";
    # Include the exact ELF interpreter and libraries used by --proxy-bin.
    copyToRoot = proxy;
    config.Labels = imageLabels;
  };
in
{
  inherit
    range-runner
    range-runner-deps
    range-harness-image
    range-proxy-image
    ;
}
