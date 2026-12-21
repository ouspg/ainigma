{
  pkgs,
  supabaseDocker,
}:
# Derive this profile from the same digest-checked upstream release as teaching.
# Storage owns schema objects referenced by the shared core migrations.
let
  # Share the range's session and Data API policy. Local ports and external
  # URLs in the CLI project do not apply on the host.
  range = builtins.fromTOML (builtins.readFile ../../../cyber-range/supabase/config.toml);
  inherit (range) auth;
  jwtExpiry = toString auth.jwt_expiry;
  databasePort = 5432;
  # systemd's IPAddressAllow sees the destination after Podman port forwarding.
  # Keep the database address stable without granting access to the whole bridge.
  subnet = "10.89.241";
  databaseAddress = "${subnet}.2";
  gatewayListen = "127.0.0.1:881";
in
assert !auth.enable_signup && !auth.enable_anonymous_sign_ins && !auth.external.github.enabled;
assert
  auth.mfa.totp.enroll_enabled && auth.mfa.totp.verify_enabled && auth.enable_refresh_token_rotation;
assert range.api.schemas == [ "range_public" ];
pkgs.runCommand "ainigma-range-supabase"
  {
    nativeBuildInputs = [ pkgs.yq-go ];
    passthru = { inherit databasePort databaseAddress gatewayListen; };
  }
  ''
    cp -R ${supabaseDocker} "$out"
    chmod -R u+w "$out"
    cd "$out"
    # Podman has no unqualified search registry. Retain the pinned digest
    # and remove the redundant tag for transports that reject tag@digest.
    yq -i '
      .services |= pick(["db", "auth", "api-gw", "rest", "storage"]) |
      .services[].image |= ("docker.io/" + sub(":[^:@/]+@"; "@")) |
      .networks.default.ipam.config = [{"subnet": "${subnet}.0/28"}] |
      .services.db.networks.default.ipv4_address = "${databaseAddress}" |
      .volumes |= pick(["db-config"]) |
      del(.services.api-gw.depends_on.studio, .services.storage.depends_on.imgproxy,
          .services.storage.environment.IMGPROXY_URL) |
      .services.storage.environment.ENABLE_IMAGE_TRANSFORMATION = "false" |
      .services.db.ports = ["127.0.0.1:${toString databasePort}:5432"] |
      .services.api-gw.ports = ["${gatewayListen}:8000"] |
      .services.auth.environment |= (
        with_entries(select(.key | test("^GOTRUE_EXTERNAL_GITHUB_") | not)) |
        .GOTRUE_DISABLE_SIGNUP = "true" |
        .GOTRUE_EXTERNAL_ANONYMOUS_USERS_ENABLED = "false" |
        .GOTRUE_EXTERNAL_PHONE_ENABLED = "false" |
        .GOTRUE_EXTERNAL_EMAIL_ENABLED = "true" |
        .GOTRUE_MFA_TOTP_ENROLL_ENABLED = "true" |
        .GOTRUE_MFA_TOTP_VERIFY_ENABLED = "true" |
        .GOTRUE_JWT_EXP = "${jwtExpiry}" |
        .GOTRUE_SESSIONS_TIMEBOX = "${auth.sessions.timebox}" |
        .GOTRUE_SESSIONS_INACTIVITY_TIMEOUT = "${auth.sessions.inactivity_timeout}" |
        .GOTRUE_SECURITY_REFRESH_TOKEN_ROTATION_ENABLED = "true" |
        .GOTRUE_SECURITY_REFRESH_TOKEN_REUSE_INTERVAL = "${toString auth.refresh_token_reuse_interval}" |
        .GOTRUE_JWT_KEYS = "''${JWT_KEYS}"
      ) |
      .services.storage.environment.JWT_JWKS = "''${JWT_JWKS}" |
      .services.rest.environment.PGRST_JWT_SECRET = "''${JWT_JWKS}" |
      .services.rest.environment.PGRST_DB_SCHEMAS = "range_public" |
      .services.rest.environment.PGRST_DB_EXTRA_SEARCH_PATH = "${pkgs.lib.concatStringsSep "," range.api.extra_search_path}" |
      .services.rest.environment.PGRST_APP_SETTINGS_JWT_EXP = "${jwtExpiry}" |
      .services.db.environment.JWT_EXP = "${jwtExpiry}"
    ' docker-compose.yml
    yq -e '(.services | length) == 5 and
      ([.services[].image | select(test("^docker[.]io/[a-z0-9._-]+/[a-z0-9._-]+@sha256:[0-9a-f]{64}$"))] | length) == 5 and
      ([.services[].ports[] | select(test("^127[.]0[.]0[.]1:") | not)] | length) == 0' docker-compose.yml >/dev/null
  ''
