#!/usr/bin/env bash
# Run the selected suite against a disposable copy of its Supabase project.
set -euo pipefail
umask 077
suite=${1:?expected db, range-db, range-stack or range-preview}
shift
case $suite in
  db) source_dir=supabase; prefix=5432; ports=5732; project=teaching ;;
  range-db|range-stack) source_dir=cyber-range/supabase; prefix=5532; ports=5832; project=range ;;
  range-preview) source_dir=cyber-range/supabase; prefix=5532; ports=5932; project=range-preview ;;
  *) exit 2 ;;
esac
exec 9>"${XDG_RUNTIME_DIR:?}/ainigma-$project-test-supabase.lock"
flock -n 9 || { echo "Another $project Supabase test project is running." >&2; exit 1; }
if [[ $suite == range-preview ]]; then
  export -n NOTIFY_SOCKET
  for setting in "${!SUPABASE_@}"; do
    if [[ $setting != SUPABASE_CLI_BINARY_OVERRIDE ]]; then unset "$setting"; fi
  done
  if [[ -n $(ss -H -ltn 'sport >= :59320 and sport <= :59329 or sport = :59410') ]]; then
    echo "Range preview requires free ports 59320–59329 and 59410." >&2
    exit 1
  fi
  project="$project-$(openssl rand -hex 8)"
else
  project="$project-test-$(openssl rand -hex 8)"
fi
export AINIGMA_DEV_SUPABASE_DIR="/tmp/$project"
if [[ $suite == range-preview ]]; then
  export SUPABASE_HOME="$AINIGMA_DEV_SUPABASE_DIR/supabase-home"
fi
dest="$AINIGMA_DEV_SUPABASE_DIR/supabase"
mkdir "$AINIGMA_DEV_SUPABASE_DIR" "$dest"
trap 'rm -rf -- "$AINIGMA_DEV_SUPABASE_DIR"' EXIT
cp -R "$source_dir"/{roles.sql,migrations} "$dest/"
sed -e "s/^project_id = .*/project_id = \"$project\"/" -e "s/$prefix/$ports/g" \
  "$source_dir/config.toml" > "$dest/config.toml"
if [[ $suite == db ]]; then
  # Teaching tests expect the standard reset fixtures. No external OAuth is needed.
  cp --parents supabase/tests/fixtures/core.sql supabase/seeds/teaching.sql "$AINIGMA_DEV_SUPABASE_DIR/"
  sed -i '/^\[auth.external.github\]$/,/^\[/{s/^enabled = true$/enabled = false/;}' "$dest/config.toml"
fi
# Exercise the normal refresh path on the first request in the Vault suite.
if [[ ${RANGE_TEST_SHORT_JWT:-0} == 1 ]]; then
  sed -i 's/^jwt_expiry = .*/jwt_expiry = 60/' "$AINIGMA_DEV_SUPABASE_DIR/supabase/config.toml"
fi
project_cli() {
  timeout 240 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" "$@"
}
dispose() {
  if [[ -n ${preview_api:-} ]]; then
    kill -TERM "$preview_api" 2>/dev/null || true
    wait "$preview_api" || true
  fi
  if [[ ${preview_registered:-} == 1 ]]; then
    timeout 45 bash infra/dev/workers.sh range down --volumes --timeout 15 >/dev/null ||
      echo "Could not remove Compose volumes for $project" >&2
  fi
  if [[ -e $AINIGMA_DEV_SUPABASE_DIR/.workers ]]; then
    echo "Worker cleanup incomplete. Retained Supabase and worker state for $AINIGMA_DEV_SUPABASE_DIR" >&2
    return 1
  fi
  project_cli stop --no-backup >/dev/null
  rm -rf -- "$AINIGMA_DEV_SUPABASE_DIR"
}
trap dispose EXIT
if [[ $suite == range-preview ]]; then trap 'exit 0' TERM; fi
echo "Starting isolated Supabase project $project"
if ! project_cli start -x studio,postgres-meta,logflare,vector,supavisor,edge-runtime,imgproxy,realtime,inbucket >/dev/null; then
  echo "Failed to start $project on ports ${ports}0–${ports}9." >&2
  exit 1
fi
if [[ $suite == range-preview ]] && ! ss -H -ltn 'sport >= :59320 and sport <= :59329' |
  awk '$4 !~ /^127[.]0[.]0[.]1:/ { bad=1 } END { exit bad || NR < 2 }'; then
  echo "Range preview Supabase must bind only to IPv4 loopback" >&2
  exit 1
fi
# Check the actual project binding before applying the Vault policy. A caller's
# libpq service or PGHOSTADDR must never redirect this privileged connection.
project_cli status -o json | jq -e --arg port "${ports}2" \
  '.DB_URL | test("^postgresql://postgres:[^@]*@127[.]0[.]0[.]1:" + $port + "/postgres$")' >/dev/null
env -i PATH="$PATH" PGHOSTADDR=127.0.0.1 PGPASSWORD=postgres \
  timeout 20 psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "${ports}2" \
  -U supabase_admin -d postgres -f supabase/vault_access.sql >/dev/null
case $suite in
  db) timeout 600 vp run supabase:test ;;
  range-db) timeout 600 vp run range:supabase:test ;;
  range-preview)
    source infra/dev/range-preview.sh
    range_preview ;;
  range-stack)
    node cyber-range/supabase/tests/fixtures/project.mjs "$1"
    export RANGE_TEST_ACCOUNT_FILE="$AINIGMA_DEV_SUPABASE_DIR/operator.json"
    bash cyber-range/tests/run.sh "$@" ;;
esac
