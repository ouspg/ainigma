#!/usr/bin/env bash
# All suites use the same Compose services and the public test challenge.
set -euo pipefail
umask 077
[[ ${AINIGMA_DEV_SUPABASE_DIR:-} =~ ^/tmp/range-test-[0-9a-f]{16}$ ]]
export AINIGMA_CHALLENGE_ROOT="$PWD/cyber-range/tests/challenges"
if [[ $1 == registration ]]; then
  cp -R "$AINIGMA_CHALLENGE_ROOT" "$AINIGMA_DEV_SUPABASE_DIR/sources"
  export AINIGMA_CHALLENGE_ROOT="$AINIGMA_DEV_SUPABASE_DIR/sources"
fi
export RANGE_ORIGIN=http://localhost:55400 RANGE_LISTEN=127.0.0.1:55400
export RANGE_GATEWAY_CERT="$AINIGMA_DEV_TLS_DIR/gateway.pem"
workers=(bash infra/dev/workers.sh range)
cleanup() {
  if ! node cyber-range/supabase/tests/fixtures/cleanup.mjs; then
    timeout 90 "${workers[@]}" down --timeout 45
    return 1
  fi
  timeout 90 "${workers[@]}" down --volumes --timeout 45
  rm "$AINIGMA_DEV_SUPABASE_DIR/.workers"
}
touch "$AINIGMA_DEV_SUPABASE_DIR/.workers"
trap cleanup EXIT
if [[ $1 == vault ]]; then
  # Exercise the real registrar and host without starting the target stack.
  timeout 650 "${workers[@]}" register
  cargo build --locked -p ainigma-range-api --bin ainigma-range-api
  RANGE_VAULT_TEST_BIN=$(cargo test --locked -p ainigma-range-api --bin ainigma-range-api \
    --no-run --message-format json | jq -er 'select(.target.name=="ainigma-range-api" and .executable!=null) | .executable')
  export RANGE_VAULT_TEST_BIN
  RANGE_PUBLISHABLE_KEY=$(timeout 15 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" status -o json | jq -er .PUBLISHABLE_KEY)
  export RANGE_PUBLISHABLE_KEY RANGE_SUPABASE_URL=http://127.0.0.1:58321
  export RANGE_ORIGIN=http://localhost:55410 RANGE_LISTEN=127.0.0.1:55410
  export RANGE_UI_DIR="$AINIGMA_DEV_SUPABASE_DIR/ui"
  timeout 90 vp run --filter @ainigma/range-operator build --outDir "$RANGE_UI_DIR"
  timeout 90 node --test cyber-range/tests/{provider-vault,chat-ui}.test.mjs
  exit 0
fi
timeout 900 "${workers[@]}" up -d
for attempt in {1..100}; do
  if [[ $(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$RANGE_ORIGIN/v1/session") == 401 ]]; then break; fi
  if (( attempt == 100 )); then "${workers[@]}" logs --tail 15; exit 1; fi
  sleep .2
done

case $1 in
  workers) timeout 300 node --test cyber-range/supabase/tests/workers.test.mjs ;;
  registration) timeout 90 node --test cyber-range/tests/registration/*.test.mjs ;;
  e2e)
    # Share loopback but give the HTTP client only public files and its account.
    mounts=()
    while read -r path; do
      [[ $path =~ ^/nix/store/[a-z0-9]{32}-[A-Za-z0-9+._?=-]+$ ]] || exit 1
      mounts+=(--ro-bind "$path" "$path")
    done < "$RANGE_BROWSER_CLOSURE"
    timeout 480 "$RANGE_BWRAP" --clearenv --unshare-all --share-net --new-session --die-with-parent \
      --cap-drop ALL --proc /proc --dev /dev --tmpfs /dev/shm --size 268435456 --tmpfs /tmp \
      --ro-bind /etc/hosts /etc/hosts "${mounts[@]}" \
      --ro-bind "$PWD/cyber-range/tests/e2e" /cyber-range/tests/e2e \
      --ro-bind "$PWD/supabase/tests/fixtures/totp.mjs" /supabase/tests/fixtures/totp.mjs \
      --ro-bind "$RANGE_TEST_ACCOUNT_FILE" /operator.json --ro-bind "$RANGE_GATEWAY_CERT" /gateway.pem \
      --setenv HOME /tmp --setenv RANGE_TEST_ACCOUNT_FILE /operator.json \
      --setenv RANGE_ORIGIN "$RANGE_ORIGIN" --setenv RANGE_GATEWAY_CERT /gateway.pem \
      --setenv RANGE_PLAYWRIGHT "$RANGE_PLAYWRIGHT" --setenv RANGE_CHROMIUM "$RANGE_CHROMIUM" \
      --setenv FONTCONFIG_FILE "$RANGE_BROWSER_FONTS" --chdir / --remount-ro / -- \
      "$RANGE_PARTICIPANT_NODE" --test --test-concurrency=1 '/cyber-range/tests/e2e/*.test.mjs'
    ;;
  *) exit 2 ;;
esac
