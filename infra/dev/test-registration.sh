#!/usr/bin/env bash
# Run through podman.sh. Each test owns a new Supabase database and private
# tmpfs-backed copies of the old Podman volumes. No worker binaries are built.
set -euo pipefail
umask 077
unset AINIGMA_DEV_ADMIN_PASSWORD
root=${AINIGMA_DEV_CREDENTIALS_DIR:?use infra/dev/podman.sh}
mkdir "$root"
[[ $(stat -f -c %T "$root") == tmpfs ]]

sql() {
  PGPASSWORD=postgres timeout 20 psql -XqwAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 59322 \
    -U supabase_admin -d postgres "$@"
}

fingerprint() {
  sql -c "select md5(string_agg(name || decrypted_secret, ',' order by name))
          from vault.decrypted_secrets where name like 'ainigma-local-%';
          select md5(string_agg(rolpassword, ',' order by rolname))
          from pg_authid where rolname like 'ainigma%_dev';"
}

register() {
  local status=0
  output=$dir/$1
  AINIGMA_DEV_CREDENTIALS_DIR="$output" bash infra/dev/workers.sh "$mode" register \
    >"$output.log" 2>&1 || status=$?
  if [[ -n ${2:-} ]]; then
    (( status != 0 )) && grep -Fq "$2" "$output.log" && return 0
  elif (( status == 0 )); then
    return 0
  fi
  echo "Unexpected registration result for $mode ($1)" >&2
  tail -n 8 "$output.log" >&2
  exit 1
}

check_project() (
  mode=$1
  project="$mode-registration-$(openssl rand -hex 8)"
  dir="$root/$project"
  export AINIGMA_DEV_SUPABASE_DIR=$dir
  files=(sandbox-worker/password ingress/password)
  if [[ $mode == range ]]; then
    source_dir=cyber-range/supabase
    files+=(builder/password builder/salt api/password)
  else
    source_dir=supabase
    export AINIGMA_DEV_OFFERING=test-course-a-test-course-a-local
  fi
  mkdir -p "$dir/supabase" "$dir/legacy"
  cp -R "$source_dir"/{roles.sql,migrations} "$dir/supabase/"
  if [[ $mode == teaching ]]; then
    mkdir "$dir/supabase/tests"
    cp -R supabase/tests/fixtures "$dir/supabase/tests/"
    cp -R supabase/seeds "$dir/supabase/"
  fi
  sed -e "s/^project_id = .*/project_id = \"$project\"/" -e 's/5[45]32/5932/g' \
    "$source_dir/config.toml" > "$dir/supabase/config.toml"
  volumes=()
  cleanup() {
    local failed=0
    timeout 90 supabase --workdir "$dir" stop --project-id "$project" --no-backup >/dev/null || failed=1
    if (( ${#volumes[@]} )); then
      timeout 20 podman volume rm "${volumes[@]}" >/dev/null || failed=1
    fi
    return "$failed"
  }
  trap cleanup EXIT
  timeout 240 supabase --workdir "$dir" db start >/dev/null
  sql -f supabase/vault_access.sql
  for service in sandbox-worker ingress builder api; do
    mkdir "$dir/legacy/$service"
    timeout 10 podman volume create --opt type=none --opt o=bind --opt device="$dir/legacy/$service" \
      "${project}_$service-credential" >/dev/null
    volumes+=("${project}_$service-credential")
  done

  register fresh
  [[ $(sql -c "select count(*) from vault.decrypted_secrets where name like 'ainigma-local-%'
      and name <> 'ainigma-local-range-pepper' and secret <> decrypted_secret
      and decrypted_secret ~ '^[0-9a-f]{64}$';") == "${#files[@]}" ]]
  [[ $(sql -c "select count(*) from pg_roles where rolname like 'ainigma%_dev'
      and has_schema_privilege(oid, 'vault', 'usage');") == 0 ]]
  [[ $(podman unshare stat -c %u:%a "$output/sandbox-worker/password") == 621:400 ]]
  [[ $(podman unshare stat -c %u:%a "$output/ingress/password") == 620:400 ]]
  state=$(fingerprint)
  for file in "${files[@]}"; do
    [[ ! -e $dir/legacy/$file ]]
    podman unshare head -c 64 "$output/$file" > "$dir/legacy/$file"
  done
  # Restore the previous stack's state without changing the PostgreSQL logins.
  sql -c "delete from vault.secrets where name like 'ainigma-local-%' and name <> 'ainigma-local-range-pepper';"
  if [[ $mode == range ]]; then
    sql -c 'alter role ainigma_range_api_dev reset all'
    mv "$dir/legacy/builder/salt" "$dir/salt"
    register missing-salt 'missing or inconsistent development secret'
    mv "$dir/salt" "$dir/legacy/builder/salt"
  fi
  mv "$dir/legacy/ingress/password" "$dir/password"
  printf '%064d' 0 > "$dir/legacy/ingress/password"
  register wrong-password 'database login failed'
  [[ $(sql -c "select count(*) from vault.secrets where name like 'ainigma-local-%-password';") == 0 ]]
  for file in "${files[@]}"; do [[ -s $dir/legacy/$file ]]; done
  mv "$dir/password" "$dir/legacy/ingress/password"

  register import
  [[ $(fingerprint) == "$state" ]]
  for file in "${files[@]}"; do [[ ! -e $dir/legacy/$file ]]; done
  if [[ $mode == range ]]; then
    [[ $(PGPASSWORD=$(<"$output/api/password") timeout 10 psql -XqwAt -h 127.0.0.1 -p 59322 \
      -U ainigma_range_api_dev -d postgres -c "select current_setting('log_parameter_max_length') = '0'
      and current_setting('log_parameter_max_length_on_error') = '0'") == t ]]
  fi
  register restart
  [[ $(fingerprint) == "$state" ]]
  [[ $(sql -c "select count(*) from pg_stat_statements s join vault.decrypted_secrets v
      on strpos(s.query, v.decrypted_secret) > 0 where v.name like 'ainigma-local-%';") == 0 ]]
  sql -c 'alter role ainigma_ingress_dev nologin'
  register revoked 'missing, disabled or unexpected service identity'
  [[ $(sql -c "select rolcanlogin from pg_roles where rolname = 'ainigma_ingress_dev';") == f ]]
  sql -c "alter role ainigma_ingress_dev login;
    delete from vault.secrets where name = 'ainigma-local-ainigma_ingress_dev-password';"
  register lost-secret 'missing or inconsistent development secret'
  echo "$mode Vault registration passed"
)

check_project range
check_project teaching
