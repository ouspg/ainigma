{
  pkgs,
  src,
  nodejs,
  npmHash,
  npmDepsHash,
  publicAuthMode,
  publicFeatureFinnish,
  publicFeatureNextActivity,
  publicSupabaseUrl,
  publicSupabasePublishableKey,
}:
let
  isWithin = prefix: path: path == prefix || pkgs.lib.hasPrefix "${prefix}/" path;

  # Layout bindings. Node, npm, the Astro adapter and the host module each fix one
  # part of this shape, so every name appears here once. `requirePath` makes a
  # rename that misses a binding fail during evaluation with the binding to edit,
  # instead of failing later inside an install phase or at deploy time.
  requirePath =
    description: path:
    if builtins.pathExists (src + "/${path}") then
      path
    else
      throw "infra/nix/packages/web.nix: ${description} at '${path}' is missing; update the layout bindings to match the repository.";

  webApp = requirePath "the application npm workspace" "apps/web";
  webDist = "${webApp}/dist"; # Astro's default outDir
  astroCache = "${webApp}/.astro"; # Astro's generated types and cache
  serverEntry = "${webDist}/server/entry.mjs"; # @astrojs/node standalone entry
  courseRoot = requirePath "the authored course root" "courses";
  assetRoot = "courses"; # runtime mount for served course assets
  wrapperName = "ainigma-web"; # ${wrapperName} binary consumed by infra/nix/modules/front.nix

  rootManifest = builtins.fromJSON (builtins.readFile (src + "/package.json"));
  webManifest = builtins.fromJSON (builtins.readFile (src + "/${webApp}/package.json"));
  npmVersion = rootManifest.devEngines.packageManager.version;

  # `nodejs` is the nixpkgs attribute pinned in flake.nix.
  nodePackage = pkgs.${nodejs};

  # NPM 12 not yet default in Node (TODO remove when it is)
  npm = pkgs.stdenv.mkDerivation {
    pname = "npm";
    version = npmVersion;
    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/npm/-/npm-${npmVersion}.tgz";
      hash = npmHash;
    };
    nativeBuildInputs = [ nodePackage ];
    dontBuild = true;
    installPhase = ''
      mkdir -p "$out/lib/node_modules/npm" "$out/bin"
      cp -R . "$out/lib/node_modules/npm/"
      ln -s "$out/lib/node_modules/npm/bin/npm-cli.js" "$out/bin/npm"
      ln -s "$out/lib/node_modules/npm/bin/npx-cli.js" "$out/bin/npx"
      patchShebangs "$out/lib/node_modules/npm/bin"
    '';
  };
  # npm validates the workspace set of the root manifest against
  # package-lock.json while installing, so every workspace directory and its
  # manifest has to be present even when the application does not build it.
  isWorkspacePath =
    path:
    builtins.elem path (map (dir: "${dir}/package.json") rootManifest.workspaces)
    || builtins.any (dir: path == dir || pkgs.lib.hasPrefix "${path}/" dir) rootManifest.workspaces;

  webSource = pkgs.lib.cleanSourceWith {
    inherit src;
    filter =
      path: _type:
      let
        absolutePath = toString path;
        rootPath = toString src;
        relativePath =
          if absolutePath == rootPath then "" else pkgs.lib.removePrefix "${rootPath}/" absolutePath;
        pathComponents = pkgs.lib.splitString "/" relativePath;
        containsNodeModules = builtins.elem "node_modules" pathComponents;
        excluded =
          containsNodeModules
          || isWithin webDist relativePath
          || isWithin astroCache relativePath
          || isWithin "target" relativePath
          || isWithin ".direnv" relativePath
          || pkgs.lib.hasSuffix ".env" relativePath
          || pkgs.lib.hasSuffix ".env.local" relativePath;
        allowed =
          relativePath == ""
          || relativePath == "package.json"
          || relativePath == "package-lock.json"
          || isWorkspacePath relativePath
          || isWithin webApp relativePath
          || isWithin courseRoot relativePath
          || isWithin "packages/design-tokens" relativePath;
      in
      !excluded && allowed;
  };

  # Dependency resolution reads package-lock.json and the workspace manifests
  # only. Keeping them in their own source tree is what makes the dependency
  # derivations below independent of application and course content.
  dependencyPaths = [
    "package.json"
    "package-lock.json"
  ]
  ++ map (dir: "${dir}/package.json") rootManifest.workspaces;
  isDependencyPath =
    path:
    builtins.elem path dependencyPaths
    || builtins.any (candidate: pkgs.lib.hasPrefix "${path}/" candidate) dependencyPaths;
  dependencySource = pkgs.lib.cleanSourceWith {
    inherit src;
    filter =
      path: _type:
      let
        absolutePath = toString path;
        rootPath = toString src;
        relativePath =
          if absolutePath == rootPath then "" else pkgs.lib.removePrefix "${rootPath}/" absolutePath;
      in
      relativePath == "" || isDependencyPath relativePath;
  };

  npmDeps = pkgs.fetchNpmDeps {
    name = "ainigma-web-${webManifest.version}-npm-deps";
    src = dependencySource;
    hash = npmDepsHash;
    fetcherVersion = 2;
  };

  # The runtime asset root is content rather than dependencies, and the build
  # validated exactly this subtree, so serve the same bytes: a standalone path
  # keyed by the course content, which no application revision invalidates.
  courseAssets = builtins.path {
    path = "${webSource}/${courseRoot}";
    name = "ainigma-web-courses";
  };

  # Production dependency tree for the standalone server. It is keyed only by
  # package-lock.json, the workspace manifests and the Node/npm pins, so
  # application and course edits reuse one store path instead of re-materialising
  # hundreds of megabytes of node_modules on every revision.
  runtimeDeps = pkgs.buildNpmPackage {
    pname = "ainigma-web-runtime-deps";
    inherit npmDeps;
    version = webManifest.version;
    src = dependencySource;
    nodejs = nodePackage;
    npmDepsFetcherVersion = 2;
    nativeBuildInputs = [ npm ];
    dontNpmBuild = true;
    # Install the production graph directly instead of pruning a development one.
    npmInstallFlags = [ "--omit=dev" ];

    # Move the installed trees into the layout the server resolves from: npm nests
    # packages that conflict with the hoisted ones under the application workspace.
    # The build directory is disposable, so nothing is copied.
    installPhase = ''
      mkdir -p "$out/${webApp}"
      mv node_modules "$out/node_modules"
      if [ -d ${webApp}/node_modules ]; then
        mv ${webApp}/node_modules "$out/${webApp}/node_modules"
      else
        mkdir "$out/${webApp}/node_modules"
      fi
      # npm links the monorepo workspaces into node_modules, and the runtime tree
      # carries only the application, so drop the links that leave it; the server
      # bundles every workspace package it imports.
      find "$out" -xtype l -delete
    '';

    passthru = {
      # The dependency trees the standalone server resolves from, in lookup order.
      # `web` links exactly this list, so a change to npm's nesting is one edit.
      moduleTrees = [
        "node_modules"
        "${webApp}/node_modules"
      ];
    };
  };

  # Exactly the trees runtimeDeps declares, linked where the server resolves from.
  # Generated from data, so a rename or a change to npm's nesting never has to be
  # chased through the install phase by hand.
  linkModuleTrees = pkgs.lib.concatMapStrings (tree: ''
    mkdir -p "$out/$(dirname ${tree})"
    ln -s ${runtimeDeps}/${tree} "$out/${tree}"
  '') runtimeDeps.moduleTrees;

  web = pkgs.buildNpmPackage {
    pname = "ainigma-web";
    inherit npmDeps;
    version = webManifest.version;
    src = webSource;
    nodejs = nodePackage;
    npmDepsFetcherVersion = 2;
    npmBuildScript = "build:web";
    nativeBuildInputs = [
      npm
      pkgs.makeWrapper
    ];

    env = {
      NODE_ENV = "production";
      PUBLIC_AUTH_MODE = publicAuthMode;
      PUBLIC_FEATURE_FINNISH = publicFeatureFinnish;
      PUBLIC_FEATURE_NEXT_ACTIVITY = publicFeatureNextActivity;
      PUBLIC_SUPABASE_URL = publicSupabaseUrl;
      PUBLIC_SUPABASE_PUBLISHABLE_KEY = publicSupabasePublishableKey;
    };

    passthru = { inherit runtimeDeps courseAssets; };

    # Only the served bundle lives here; the asset root and the dependency trees
    # are shared references, so this phase only moves one directory and links the
    # rest. The links are generated from the layout bindings and from the trees
    # runtimeDeps declares, so a rename never has to be chased through them.
    installPhase = ''
      mkdir -p "$out/bin" "$out/${webApp}"
      mv ${webApp}/dist "$out/${webDist}"
      # The wrapper runs this exact entry, so a change to the adapter's output
      # shape fails here rather than on the deployed host.
      test -f "$out/${serverEntry}"
      ln -s ${courseAssets} "$out/${assetRoot}"
      ${linkModuleTrees}
      ln -s ${nodePackage}/bin/node "$out/bin/node"
      makeWrapper ${nodePackage}/bin/node "$out/bin/${wrapperName}" \
        --add-flags "$out/${serverEntry}" \
        --set-default AINIGMA_COURSE_ASSET_ROOT "$out/${assetRoot}"
    '';
  };
in
web
