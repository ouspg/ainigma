{
  pkgs,
  supabase,
  stateDirectory,
}:
# Patches the pinned Supabase docker tree for the NixOS module. Built both for
# the target system (x86_64-linux, used by the service) and for aarch64-darwin
# (local verification of the compose patching).
let
  supabaseDocker = pkgs.runCommand "supabase-docker" { } ''
    cp -R ${supabase}/docker "$out"
    chmod -R u+w "$out"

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
in
{
  inherit supabaseDocker;
}
