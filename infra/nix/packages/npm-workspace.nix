{
  pkgs,
  src,
  npmDepsHash,
}:
let
  # npm validates every workspace manifest against the root lockfile, even
  # when installing dependencies for just one workspace.
  manifest = builtins.fromJSON (builtins.readFile (src + "/package.json"));
  dependencyPaths = [
    "package.json"
    "package-lock.json"
  ]
  ++ map (dir: "${dir}/package.json") manifest.workspaces;

  workspaceSource =
    include:
    pkgs.lib.cleanSourceWith {
      inherit src;
      filter =
        path: _type:
        let
          relativePath = pkgs.lib.removePrefix "${toString src}/" (toString path);
        in
        toString path == toString src
        || builtins.elem relativePath dependencyPaths
        || builtins.any (candidate: pkgs.lib.hasPrefix "${relativePath}/" candidate) dependencyPaths
        || include relativePath;
    };

  dependencySource = workspaceSource (_: false);
  npmDepsFetcherVersion = 2;
  npmDeps = pkgs.fetchNpmDeps {
    name = "ainigma-workspace-npm-deps";
    src = dependencySource;
    hash = npmDepsHash;
    fetcherVersion = npmDepsFetcherVersion;
  };
in
{
  # Cache an installed workspace independently of its source files. Keep the
  # monorepo layout so npm's relative links to sibling workspaces still work.
  installDependencies =
    {
      app,
      pname,
      version,
      nodejs,
      npm,
      extraInstallFlags,
    }:
    pkgs.buildNpmPackage {
      inherit
        pname
        version
        nodejs
        npmDeps
        npmDepsFetcherVersion
        ;
      src = dependencySource;
      nativeBuildInputs = [ npm ];
      npmInstallFlags = [ "--workspace=${app}" ] ++ extraInstallFlags;
      dontNpmBuild = true;
      installPhase = ''
        mkdir -p "$out"
        mv -- * "$out/"
      '';
    };

  inherit
    workspaceSource
    dependencySource
    npmDeps
    npmDepsFetcherVersion
    ;
}
