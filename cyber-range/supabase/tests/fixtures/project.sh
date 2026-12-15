#!/usr/bin/env bash
# Allocate a disposable copy of the range project. No offering, release, job,
# challenge or score is seeded. The tests provision only a Supabase user.
set -euo pipefail
umask 077
project="range-test-$(openssl rand -hex 8)"
export AINIGMA_DEV_SUPABASE_DIR="/tmp/$project"
mkdir "$AINIGMA_DEV_SUPABASE_DIR" "$AINIGMA_DEV_SUPABASE_DIR/supabase"
cp -R cyber-range/supabase/{roles.sql,migrations} "$AINIGMA_DEV_SUPABASE_DIR/supabase/"
sed -e "s/^project_id = .*/project_id = \"$project\"/" -e 's/5532/5832/g' \
  cyber-range/supabase/config.toml > "$AINIGMA_DEV_SUPABASE_DIR/supabase/config.toml"
# Exercise the normal refresh path on the first request in the Vault suite.
if [[ ${RANGE_TEST_SHORT_JWT:-0} == 1 ]]; then
  sed -i 's/^jwt_expiry = .*/jwt_expiry = 60/' "$AINIGMA_DEV_SUPABASE_DIR/supabase/config.toml"
fi
project_cli() {
  timeout 240 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" "$@"
}
dispose() {
  if [[ -e $AINIGMA_DEV_SUPABASE_DIR/.workers ]]; then
    echo "Worker cleanup incomplete. Retained Supabase and worker state for $AINIGMA_DEV_SUPABASE_DIR" >&2
    return 1
  fi
  project_cli stop --no-backup >/dev/null
  rm -rf -- "$AINIGMA_DEV_SUPABASE_DIR"
}
trap dispose EXIT
echo "Starting isolated Supabase project $project"
project_cli start -x studio,postgres-meta,logflare,vector,supavisor,edge-runtime,imgproxy,realtime,inbucket >/dev/null
PGPASSWORD=postgres timeout 20 psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 58322 \
  -U supabase_admin -d postgres -f supabase/vault_access.sql >/dev/null
node cyber-range/supabase/tests/fixtures/project.mjs
export RANGE_TEST_ACCOUNT_FILE="$AINIGMA_DEV_SUPABASE_DIR/operator.json"
"$@"
