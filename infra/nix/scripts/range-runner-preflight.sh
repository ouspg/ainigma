#!/usr/bin/env bash
# The service and packaged test run these probes with the loaded release images.
set -euo pipefail
runner=${1:?expected runner executable}
harness=${2:?expected harness image}
proxy=${3:?expected proxy image}
[[ "$RANGE_RUNNER_TOKEN" =~ ^[0-9a-f]{64}$ && "$RANGE_AGENT_API_PORT" =~ ^[0-9]{1,5}$ ]]
export -n RANGE_RUNNER_TOKEN
unset RANGE_DATABASE_URL RANGE_PUBLISHABLE_KEY
rm -f "${RUNTIME_DIRECTORY:?}/ready"
timeout 20 podman run --rm --pull=never --network=none --cap-drop=ALL --read-only \
  --security-opt=no-new-privileges --label io.ainigma.runner.managed=v1 \
  "$proxy" /bin/ainigma-range-proxy --help >/dev/null
timeout 20 "$runner" --probe ainigma-acp-v2 --podman --podman-image "$harness"
# No claims during preflight. This lease ID cannot be generated.
printf 'Authorization: Bearer %s\n' "$RANGE_RUNNER_TOKEN" |
  curl -q --noproxy '*' -fsS --max-time 8 -H @- \
    --json '{"lease_id":"00000000-0000-0000-0000-000000000000"}' \
    "http://127.0.0.1:$RANGE_AGENT_API_PORT/v1/runner/heartbeat" |
  jq -e '. == {"valid":false,"expires_at":null}' >/dev/null
target=00000000-0000-0000-0000-000000000000.targets.test
status=$(curl -q --noproxy '*' -sS --max-time 5 --resolve "$target:55401:127.0.0.1" \
  --cacert "$RANGE_GATEWAY_CERT" -o /dev/null -w '%{http_code}' "https://$target:55401/")
[[ $status == 401 ]]
touch "$RUNTIME_DIRECTORY/ready"
