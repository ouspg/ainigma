{
  pkgs,
  supabase,
  stateDirectory,
  images,
}:
# The release-pinned Supabase tree owns image tags; this package adds the
# centrally declared immutable digest for every repository.
assert pkgs.lib.all (digest: builtins.match "sha256:[0-9a-f]{64}" digest != null) (builtins.attrValues images); let
  supabaseDocker = pkgs.runCommand "supabase-docker" {} ''
    cp -R ${supabase}/docker "$out"
    chmod -R u+w "$out"

    ${pkgs.lib.concatMapStringsSep "\n" (repository: ''
      image_pattern='^[[:space:]]*image:[[:space:]]+${repository}:[^[:space:]@]+[[:space:]]*$'
      if [ "$(grep -Ec "$image_pattern" "$out/docker-compose.yml")" -ne 1 ]; then
        echo "Expected exactly one image for ${repository} in the pinned Supabase release" >&2
        exit 1
      fi
      image_reference="$(grep -E "$image_pattern" "$out/docker-compose.yml" \
        | sed -E 's/^[[:space:]]*image:[[:space:]]+([^[:space:]]+)[[:space:]]*$/\1/')"
      substituteInPlace "$out/docker-compose.yml" \
        --replace-fail "image: $image_reference" "image: $image_reference@${images.${repository}}"
    '') (builtins.attrNames images)}

    if grep -Eq '^[[:space:]]*image:[[:space:]]+[^[:space:]@]+$' "$out/docker-compose.yml"; then
      echo "An unpinned Supabase image remains" >&2
      exit 1
    fi

    # add-new-auth-keys.sh normally enables these after generating ES256 keys.
    # Our Compose file is immutable, so enable them during the Nix build.
    sed -i \
      -e '/^[[:space:]]*#GOTRUE_JWT_KEYS:/ s/#//' \
      -e '/^[[:space:]]*#API_JWT_JWKS:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#JWT_JWKS:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#SUPABASE_JWKS:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#[[:space:]]*GOTRUE_EXTERNAL_GITHUB_ENABLED:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#[[:space:]]*GOTRUE_EXTERNAL_GITHUB_CLIENT_ID:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#[[:space:]]*GOTRUE_EXTERNAL_GITHUB_SECRET:/ s/#[[:space:]]*//' \
      -e '/^[[:space:]]*#[[:space:]]*GOTRUE_EXTERNAL_GITHUB_REDIRECT_URI:/ s/#[[:space:]]*//' \
      "$out/docker-compose.yml"

    # GoTrue has no per-refresh-token TTL, so session length is bounded by two
    # policies: GOTRUE_SESSIONS_TIMEBOX is the absolute lifetime from sign-in,
    # and GOTRUE_SESSIONS_INACTIVITY_TIMEOUT ends a session that goes unused.
    # 720h = 30 days and 336h = 14 days. Rotation is pinned on so refresh-token
    # reuse detection is guaranteed, with the 10 second reuse interval that
    # absorbs concurrent refreshes from multiple tabs or SSR requests.
    # Each inserted line carries ten leading spaces here so that the common
    # four-space dedent leaves the auth service's six-space YAML nesting. An
    # environment may override any default from its Supabase env file.
    substituteInPlace "$out/docker-compose.yml" \
      --replace-fail '      GOTRUE_JWT_EXP: ''${JWT_EXPIRY}' '      GOTRUE_JWT_EXP: ''${JWT_EXPIRY}
          GOTRUE_SESSIONS_TIMEBOX: ''${SESSIONS_TIMEBOX:-720h}
          GOTRUE_SESSIONS_INACTIVITY_TIMEOUT: ''${SESSIONS_INACTIVITY_TIMEOUT:-336h}
          GOTRUE_SECURITY_REFRESH_TOKEN_ROTATION_ENABLED: ''${REFRESH_TOKEN_ROTATION_ENABLED:-true}
          GOTRUE_SECURITY_REFRESH_TOKEN_REUSE_INTERVAL: ''${REFRESH_TOKEN_REUSE_INTERVAL:-10}'

    for setting in \
      GOTRUE_JWT_KEYS \
      API_JWT_JWKS \
      JWT_JWKS \
      SUPABASE_JWKS \
      GOTRUE_EXTERNAL_GITHUB_ENABLED \
      GOTRUE_EXTERNAL_GITHUB_CLIENT_ID \
      GOTRUE_EXTERNAL_GITHUB_SECRET \
      GOTRUE_EXTERNAL_GITHUB_REDIRECT_URI \
      GOTRUE_SESSIONS_TIMEBOX \
      GOTRUE_SESSIONS_INACTIVITY_TIMEOUT \
      GOTRUE_SECURITY_REFRESH_TOKEN_ROTATION_ENABLED \
      GOTRUE_SECURITY_REFRESH_TOKEN_REUSE_INTERVAL; do
      if ! grep -q "^[[:space:]]*$setting:" "$out/docker-compose.yml"; then
        echo "Failed to enable $setting in docker-compose.yml" >&2
        exit 1
      fi
    done

    # Keep mutable state outside the Nix store. All other bind mounts use the
    # immutable, pinned Supabase configuration directly.
    substituteInPlace "$out/docker-compose.yml" \
      --replace-fail "./volumes/snippets" "${stateDirectory}/volumes/snippets" \
      --replace-fail "./volumes/storage" "${stateDirectory}/volumes/storage" \
      --replace-fail "./volumes/db/data" "${stateDirectory}/volumes/db/data" \
      --replace-fail "deno-cache:/root/.cache/deno" "${stateDirectory}/volumes/deno-cache:/root/.cache/deno" \
      --replace-fail "./volumes/" "$out/volumes/"

    sed -i \
      -e "\|$out/volumes/| s/:ro,z$/:ro/" \
      -e "\|$out/volumes/| s/:z$/:ro/" \
      -e "\|$out/volumes/| s/:Z$/:ro/" \
      "$out/docker-compose.yml"

    if grep -q '^[[:space:]]*- \./volumes/' "$out/docker-compose.yml"; then
      echo "An unhandled relative Supabase volume remains" >&2
      exit 1
    fi
  '';
in {
  inherit supabaseDocker;
}
