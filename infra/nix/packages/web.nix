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
}: let
  isWithin = prefix: path: path == prefix || pkgs.lib.hasPrefix "${prefix}/" path;
  rootManifest = builtins.fromJSON (builtins.readFile (src + "/package.json"));
  webManifest = builtins.fromJSON (builtins.readFile (src + "/apps/web/package.json"));
  npmVersion = rootManifest.devEngines.packageManager.version;

  # `nodejs` is the nixpkgs attribute pinned in flake.nix.
  nodePackage = pkgs.${nodejs};

  # NPM 12 not yet default in Node
  npm = pkgs.stdenv.mkDerivation {
    pname = "npm";
    version = npmVersion;
    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/npm/-/npm-${npmVersion}.tgz";
      hash = npmHash;
    };
    nativeBuildInputs = [nodePackage];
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
  isWorkspacePath = path:
    builtins.elem path (map (dir: "${dir}/package.json") rootManifest.workspaces)
    || builtins.any (dir: path == dir || pkgs.lib.hasPrefix "${path}/" dir) rootManifest.workspaces;

  webSource = pkgs.lib.cleanSourceWith {
    inherit src;
    filter = path: _type: let
      absolutePath = toString path;
      rootPath = toString src;
      relativePath =
        if absolutePath == rootPath
        then ""
        else pkgs.lib.removePrefix "${rootPath}/" absolutePath;
      pathComponents = pkgs.lib.splitString "/" relativePath;
      containsNodeModules = builtins.elem "node_modules" pathComponents;
      excluded =
        containsNodeModules
        || isWithin "apps/web/dist" relativePath
        || isWithin "apps/web/.astro" relativePath
        || isWithin "target" relativePath
        || isWithin ".direnv" relativePath
        || pkgs.lib.hasSuffix ".env" relativePath
        || pkgs.lib.hasSuffix ".env.local" relativePath;
      allowed =
        relativePath
        == ""
        || relativePath == "package.json"
        || relativePath == "package-lock.json"
        || isWorkspacePath relativePath
        || isWithin "apps/web" relativePath
        || isWithin "courses" relativePath
        || isWithin "packages/design-tokens" relativePath;
    in
      !excluded && allowed;
  };

  web = pkgs.buildNpmPackage {
    pname = "ainigma-web";
    inherit npmDepsHash;
    version = webManifest.version;
    src = webSource;
    nodejs = nodePackage;
    npmDepsFetcherVersion = 2;
    npmBuildScript = "build:web";
    nativeBuildInputs = [npm pkgs.makeWrapper];

    env = {
      NODE_ENV = "production";
      PUBLIC_AUTH_MODE = publicAuthMode;
      PUBLIC_FEATURE_FINNISH = publicFeatureFinnish;
      PUBLIC_FEATURE_NEXT_ACTIVITY = publicFeatureNextActivity;
      PUBLIC_SUPABASE_URL = publicSupabaseUrl;
      PUBLIC_SUPABASE_PUBLISHABLE_KEY = publicSupabasePublishableKey;
    };

    installPhase = ''
      mkdir -p "$out/bin" "$out/apps/web/dist" "$out/courses"
      cp -R apps/web/dist/. "$out/apps/web/dist/"
      cp -R courses/. "$out/courses/"

      # The standalone server keeps its dependencies external: it imports React,
      # Astro's runtime packages, the Node adapter's session driver, and the image
      # service from node_modules. It also resolves the app-scoped dependency tree
      # first, because npm nests packages that conflict with the hoisted ones, so
      # keep both trees beside the bundle and the Node runtime that starts them.
      npm prune --omit=dev --no-save
      mkdir -p "$out/node_modules" "$out/apps/web/node_modules"
      cp -R node_modules/. "$out/node_modules/"
      if [ -d apps/web/node_modules ]; then
        cp -R apps/web/node_modules/. "$out/apps/web/node_modules/"
      fi
      # npm links the monorepo workspaces into node_modules. The runtime tree
      # carries only the application, so drop the links that leave it; the server
      # bundles every workspace package it imports.
      find "$out/node_modules" "$out/apps/web/node_modules" -xtype l -delete
      ln -s ${nodePackage}/bin/node "$out/bin/node"
      makeWrapper ${nodePackage}/bin/node "$out/bin/ainigma-web" \
        --add-flags "$out/apps/web/dist/server/entry.mjs" \
        --set-default AINIGMA_COURSE_ASSET_ROOT "$out/courses"
    '';
  };
in
  web
