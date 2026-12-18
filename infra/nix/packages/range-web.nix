{
  pkgs,
  src,
  nodejs,
  npm,
  npmDepsHash,
}:
let
  app = "apps/range-web";
  manifest = builtins.fromJSON (builtins.readFile (src + "/${app}/package.json"));
  workspace = import ./npm-workspace.nix {
    inherit pkgs src npmDepsHash;
  };
  nodePackage = pkgs.${nodejs};

  range-web-deps = workspace.installDependencies {
    inherit app npm;
    pname = "ainigma-range-web-deps";
    inherit (manifest) version;
    nodejs = nodePackage;
    # The root provides Vite+.
    extraInstallFlags = [ "--include-workspace-root" ];
  };

  webSource = pkgs.lib.fileset.toSource {
    root = src;
    fileset = pkgs.lib.fileset.unions [
      (src + "/vite.config.ts")
      (src + "/${app}/astro.config.mjs")
      (src + "/${app}/tsconfig.json")
      (src + "/${app}/src")
      (src + "/cyber-range/client/src")
    ];
  };

  range-web = pkgs.stdenvNoCC.mkDerivation {
    pname = "ainigma-range-web";
    inherit (manifest) version;
    src = range-web-deps;
    nativeBuildInputs = [
      npm
      nodePackage
    ];
    # The API serves these files directly. Keep the build toolchain and
    # dependency cache out of the deployed closure.
    allowedReferences = [ ];
    env.ASTRO_TELEMETRY_DISABLED = "1";
    buildPhase = ''
      export HOME="$TMPDIR"
      cp -R --no-preserve=mode ${webSource}/. .
      node_modules/.bin/vp run --filter ${pkgs.lib.escapeShellArg manifest.name} build
    '';
    installPhase = ''
      test -s ${app}/dist/index.html
      mv ${app}/dist "$out"
    '';
  };
in
{
  inherit range-web range-web-deps;
  inherit (workspace) npmDeps;
}
