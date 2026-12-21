# Sourced by the disposable Supabase launcher after its database is ready.

range_preview() {
  local dir=$AINIGMA_DEV_SUPABASE_DIR
  local origin=http://127.0.0.1:59410
  local key password process_status
  export -n NOTIFY_SOCKET

  # Capture the finished site while the managed output directory is locked.
  (
    source infra/dev/operations.sh
    build_site range-web apps/range-web
    cp -R -- "$AINIGMA_DEV_DIST" "$dir/ui"
  )
  SQLX_OFFLINE=true timeout 600 cargo build --locked -p ainigma-range-api --bin ainigma-range-api
  cp -- "${CARGO_TARGET_DIR:?}/debug/ainigma-range-api" "$dir/range-api"

  preview_registered=1
  AINIGMA_DEV_ADMIN_PASSWORD=postgres timeout 650 bash infra/dev/workers.sh range register
  node cyber-range/supabase/tests/fixtures/project.mjs preview
  node cyber-range/supabase/tests/fixtures/preview.mjs

  key=$(project_cli status -o json | jq -er '
    select(.API_URL == "http://127.0.0.1:59321") |
    .PUBLISHABLE_KEY | select(startswith("sb_publishable_"))')
  password=$(<"${AINIGMA_DEV_CREDENTIALS_DIR:?}/api/password")
  [[ $password =~ ^[0-9a-f]{64}$ ]]
  (
    # Pass the preview's restricted database login in process memory only.
    # Keep launch environment settings from other checkouts out of this API.
    mapfile -t variables < <(compgen -e)
    export -n "${variables[@]}"
    export RANGE_ORIGIN="$origin" RANGE_LISTEN=127.0.0.1:59410
    export RANGE_SUPABASE_URL=http://127.0.0.1:59321 RANGE_PUBLISHABLE_KEY="$key"
    export RANGE_DATABASE_URL="postgresql://ainigma_range_api_dev:$password@127.0.0.1:59322/postgres"
    export RANGE_UI_DIR="$dir/ui" RANGE_CODEX_AVAILABLE=0 RANGE_ACP_HARNESS_AVAILABLE=1
    exec "$dir/range-api"
  ) &
  preview_api=$!
  unset password
  for _ in {1..100}; do
    kill -0 "$preview_api"
    if curl --noproxy '*' -fsS --max-time 2 "$origin/" >/dev/null 2>&1 &&
       [[ $(curl --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 2 "$origin/v1/session") == 401 ]]; then
      printf 'Range preview at %s\nOperator accounts at %s/operator.json and %s/peer.json\n' \
        "$origin" "$dir" "$dir"
      NOTIFY_SOCKET="${NOTIFY_SOCKET:?run through ./ainigma dev start range-preview}" \
        systemd-notify --ready --status="$origin"
      process_status=0
      wait "$preview_api" || process_status=$?
      preview_api=
      return "$process_status"
    fi
    sleep 0.2
  done
  echo "Range preview API did not become ready" >&2
  return 1
}
