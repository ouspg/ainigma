#!/usr/bin/env bash
# Launch only the trusted range host or its provider-key provisioning command.
set -euo pipefail
umask 077
export -n AINIGMA_DEV_ADMIN_PASSWORD
: "${RANGE_CATALOG_OWNER:?set the enabled operator UUID for this catalog}"
case "${1:-}" in
  console) [[ $# == 1 ]] || exit 2 ;;
  vault-compatible) [[ $# == 2 || ( $# == 3 && $3 == --rotate ) ]] || exit 2 ;;
  *) exit 2 ;;
esac

if [[ -z ${RANGE_API_BIN:-} ]]; then
  cargo build --locked -p ainigma-range-api --bin ainigma-range-api </dev/null
  export RANGE_API_BIN="${CARGO_TARGET_DIR:?use nix develop .#range}/debug/ainigma-range-api"
fi
[[ $RANGE_API_BIN == /* && -x $RANGE_API_BIN ]] || exit 2

# A managed host can already have an in-memory connection from its registrar.
# Otherwise bootstrap only the standard local project, never a remote URL.
if [[ ! -v RANGE_DATABASE_URL ]]; then
  [[ -z ${AINIGMA_DEV_SUPABASE_DIR:-} ]] || exit 2
  RANGE_PUBLISHABLE_KEY=$(bash infra/dev/podman.sh timeout 15 supabase --workdir cyber-range status -o json </dev/null |
    jq -er 'select(.API_URL == "http://127.0.0.1:55321" and
      (.DB_URL | test("^postgresql://postgres:[^@]*@127[.]0[.]0[.]1:55322/postgres$"))) |
      .PUBLISHABLE_KEY | select(startswith("sb_publishable_"))')
  password=$(PGHOSTADDR=127.0.0.1 PGREQUIREAUTH=scram-sha-256,md5 PGPASSWORD="${AINIGMA_DEV_ADMIN_PASSWORD:-postgres}" \
    timeout 8 psql -XqwAt -v ON_ERROR_STOP=1 \
    -h 127.0.0.1 -p 55322 -d postgres -U supabase_admin \
    -c "select decrypted_secret from vault.decrypted_secrets
        where name = 'ainigma-local-ainigma_range_api_dev-password'" </dev/null)
  if [[ ! $password =~ ^[0-9a-f]{64}$ ]]; then
    echo "Missing API credential. Run vp run dev:workers range register first." >&2
    exit 1
  fi
  export RANGE_SUPABASE_URL=http://127.0.0.1:55321 RANGE_PUBLISHABLE_KEY
  export RANGE_DATABASE_URL="postgresql://ainigma_range_api_dev:$password@127.0.0.1:55322/postgres"
  unset password
fi
unset AINIGMA_DEV_ADMIN_PASSWORD
if [[ $1 == console ]]; then
  exec node packages/range-evaluation-runner/src/console-api.ts
fi
exec "$RANGE_API_BIN" "$@"
