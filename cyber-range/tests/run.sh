#!/usr/bin/env bash
# Range suites share the isolated Supabase project and synthetic challenge.
set -euo pipefail
umask 077
[[ ${AINIGMA_DEV_SUPABASE_DIR:-} =~ ^/tmp/range-test-[0-9a-f]{16}$ ]]
export AINIGMA_CHALLENGE_ROOT="$AINIGMA_DEV_SUPABASE_DIR/sources"
sh cyber-range/tests/challenges/prepare.sh "$AINIGMA_CHALLENGE_ROOT"
export RANGE_ORIGIN=http://localhost:55400 RANGE_LISTEN=127.0.0.1:55400
export RANGE_GATEWAY_CERT="$AINIGMA_DEV_TLS_DIR/gateway-ca.pem"
export RANGE_GATEWAY_LEAF="$AINIGMA_DEV_TLS_DIR/gateway-leaf.pem"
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
if [[ $1 == history ]]; then
  # Register credentials, then exercise source attestation without starting any targets.
  timeout 650 "${workers[@]}" register
  cargo build --locked -p ainigma-range-api -p ainigma-artifact-builder \
    --bin ainigma-range-api --bin ainigma-artifact-builder
  RANGE_TEST_GIT=$(command -v git)
  export RANGE_TEST_GIT
  RANGE_PUBLISHABLE_KEY=$(timeout 15 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" status -o json | jq -er .PUBLISHABLE_KEY)
  export RANGE_PUBLISHABLE_KEY RANGE_SUPABASE_URL=http://127.0.0.1:58321
  export RANGE_ORIGIN=http://localhost:59411 RANGE_LISTEN=127.0.0.1:59411
  timeout 110 node --test cyber-range/tests/release-history.test.mjs
  exit 0
fi
if [[ $1 == vault ]]; then
  # Exercise the real registrar and host without starting the target stack.
  timeout 650 "${workers[@]}" register
  cargo build --locked -p ainigma-range-api --bin ainigma-range-api
  RANGE_VAULT_TEST_BIN=$(cargo test --locked -p ainigma-range-api --bin ainigma-range-api \
    --no-run --message-format json | jq -er 'select(.target.name=="ainigma-range-api" and .executable!=null) | .executable')
  export RANGE_VAULT_TEST_BIN
  RANGE_PUBLISHABLE_KEY=$(timeout 15 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" status -o json | jq -er .PUBLISHABLE_KEY)
  export RANGE_PUBLISHABLE_KEY RANGE_SUPABASE_URL=http://127.0.0.1:58321
  export RANGE_ORIGIN=http://localhost:59412 RANGE_LISTEN=127.0.0.1:59412
  export RANGE_UI_DIR="$AINIGMA_DEV_SUPABASE_DIR/ui"
  timeout 90 vp run --filter @ainigma/range-operator build --outDir "$RANGE_UI_DIR"
  timeout 90 node --test cyber-range/tests/{provider-vault,chat-ui}.test.mjs
  exit 0
fi
if [[ $1 == packaged ]]; then
  : "${RANGE_PACKAGED_API_BIN:?missing packaged Range API}"
  : "${RANGE_PACKAGED_GATEWAY_BIN:?missing packaged gateway}"
  : "${RANGE_PACKAGED_UI_DIR:?missing packaged console}"
  : "${RANGE_PACKAGED_RUNNER_BIN:?missing packaged Range runner}"
  : "${RANGE_PACKAGED_PROXY_BIN:?missing packaged Range proxy}"
  : "${RANGE_PACKAGED_PODMAN_BIN:?missing packaged test Podman wrapper}"
  : "${RANGE_PACKAGED_HARNESS_IMAGE:?missing packaged harness image}"
  : "${RANGE_PACKAGED_PROXY_IMAGE:?missing packaged proxy image}"
  timeout 900 "${workers[@]}" up -d sandbox-worker ingress artifact-builder
  RANGE_PUBLISHABLE_KEY=$(timeout 15 supabase --workdir "$AINIGMA_DEV_SUPABASE_DIR" status -o json | jq -er .PUBLISHABLE_KEY)
  export RANGE_PUBLISHABLE_KEY RANGE_SUPABASE_URL=http://127.0.0.1:58321
  # Match the VPS's delegated cgroupfs parent and let systemd reap descendants.
  systemd-run --user --pipe --wait --collect --quiet --working-directory="$PWD" \
    -p Delegate=true -p DelegateSubgroup=runner -p RuntimeMaxSec=180 \
    --setenv=PATH --setenv=AINIGMA_DEV_{CREDENTIALS_DIR,SUPABASE_DIR,TLS_DIR} \
    --setenv=RANGE_{ORIGIN,GATEWAY_CERT,TEST_ACCOUNT_FILE,SUPABASE_URL,PUBLISHABLE_KEY} \
    --setenv=RANGE_PACKAGED_{API_BIN,GATEWAY_BIN,UI_DIR,RUNNER_BIN,PROXY_BIN,PODMAN_BIN,HARNESS_IMAGE,PROXY_IMAGE} \
    "$(type -P node)" --test cyber-range/tests/packaged-runner.test.mjs
  exit 0
fi
if [[ $1 == e2e || $1 == parallel ]]; then
  RANGE_RUNNER_TOKEN=$(openssl rand -hex 32)
  export RANGE_RUNNER_TOKEN
  # Exercise both the single-slot console and a larger configured pool.
  export RANGE_RUNNER_CONCURRENCY=1
  if [[ $1 == parallel ]]; then export RANGE_RUNNER_CONCURRENCY=4; fi
  # The browser acceptance suite signs in through the operator console.
  export RANGE_ORIGIN=http://localhost:55410
  mkdir -m 700 "$AINIGMA_DEV_SUPABASE_DIR/catalog"
  cp cyber-range/tests/e2e/catalog.json "$AINIGMA_DEV_SUPABASE_DIR/catalog/catalog.json"
  chmod 600 "$AINIGMA_DEV_SUPABASE_DIR/catalog/catalog.json"
  export AINIGMA_DEV_CATALOG_DIR="$AINIGMA_DEV_SUPABASE_DIR/catalog"
  export RANGE_CATALOG_FILE=/catalog/catalog.json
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
  e2e|parallel)
    timeout 90 node --test cyber-range/tests/parallel.test.mjs
    if [[ $1 == parallel ]]; then exit 0; fi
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
      --ro-bind "$PWD/packages/range-evaluation-runner" /repo/packages/range-evaluation-runner \
      --ro-bind "$PWD/cyber-range/client" /repo/cyber-range/client \
      --ro-bind "$PWD/node_modules" /repo/node_modules \
      --ro-bind "$PWD/supabase/tests/fixtures/totp.mjs" /supabase/tests/fixtures/totp.mjs \
      --ro-bind "$RANGE_TEST_ACCOUNT_FILE" /operator.json --ro-bind "$RANGE_GATEWAY_CERT" /gateway.pem \
      --ro-bind "$AINIGMA_DEV_SUPABASE_DIR/peer.json" /peer.json \
      --ro-bind "$RANGE_GATEWAY_LEAF" /gateway-leaf.pem \
      --setenv HOME /tmp --setenv RANGE_TEST_ACCOUNT_FILE /operator.json \
      --setenv RANGE_TEST_PEER_FILE /peer.json \
      --setenv RANGE_ORIGIN "$RANGE_ORIGIN" --setenv RANGE_GATEWAY_CERT /gateway.pem \
      --setenv RANGE_GATEWAY_LEAF /gateway-leaf.pem \
      --setenv RANGE_PLAYWRIGHT "$RANGE_PLAYWRIGHT" --setenv RANGE_CHROMIUM "$RANGE_CHROMIUM" \
      --setenv FONTCONFIG_FILE "$RANGE_BROWSER_FONTS" --setenv RANGE_BROWSER_FONTS "$RANGE_BROWSER_FONTS" \
      "$RANGE_PARTICIPANT_NODE" --test --test-concurrency=1 '/cyber-range/tests/e2e/*.test.mjs'
    ;;
  *) exit 2 ;;
esac
