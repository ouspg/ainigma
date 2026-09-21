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

    for setting in \
      GOTRUE_JWT_KEYS \
      API_JWT_JWKS \
      JWT_JWKS \
      SUPABASE_JWKS \
      GOTRUE_EXTERNAL_GITHUB_ENABLED \
      GOTRUE_EXTERNAL_GITHUB_CLIENT_ID \
      GOTRUE_EXTERNAL_GITHUB_SECRET \
      GOTRUE_EXTERNAL_GITHUB_REDIRECT_URI; do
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
