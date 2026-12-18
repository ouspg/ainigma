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
  inherit
    workspaceSource
    dependencySource
    npmDeps
    npmDepsFetcherVersion
    ;
}
