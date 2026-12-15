#!/usr/bin/env bash
# Select the Supabase project and Compose services. Run via podman.sh.
set -euo pipefail
umask 077
# Only registration receives the local administrator password, over stdin.
export -n AINIGMA_DEV_ADMIN_PASSWORD
export AINIGMA_DEV_MODE=${1:?choose teaching or range}
shift
unset COMPOSE_PROFILES
compose=(podman-compose -f infra/dev/compose.yaml --podman-stop-args=--ignore --podman-rm-args=--ignore)
case $AINIGMA_DEV_MODE in
  teaching)
    export AINIGMA_DEV_PROJECT=ainigma-dev
    supabase_dir=.
    ;;
  range)
    export AINIGMA_DEV_PROJECT=ainigma-range-dev AINIGMA_DEV_OFFERING=
    supabase_dir=cyber-range
    compose+=(--profile range)
    ;;
  *) exit 2 ;;
esac
export COMPOSE_PROJECT_NAME=$AINIGMA_DEV_PROJECT
if [[ -n ${AINIGMA_DEV_SUPABASE_DIR:-} ]]; then
  supabase_dir=$AINIGMA_DEV_SUPABASE_DIR
  COMPOSE_PROJECT_NAME=${supabase_dir##*/}
  [[ $COMPOSE_PROJECT_NAME =~ ^$AINIGMA_DEV_MODE-[a-z0-9-]{1,54}$ ]] || exit 2
  unset RANGE_CATALOG_OWNER
else
  compose+=(--profile watch)
  if [[ $AINIGMA_DEV_MODE == range ]]; then compose+=(--profile console); fi
  # Disposable suites hold the same lock across their detached up and down.
  exec 9>"${XDG_RUNTIME_DIR:?}/ainigma-$AINIGMA_DEV_MODE-workers.lock"
  flock -n 9 || { echo "A $AINIGMA_DEV_MODE worker stack is already running" >&2; exit 1; }
fi
compose+=(-p "$COMPOSE_PROJECT_NAME")
if [[ $# == 0 ]]; then set -- up; fi
action=$1
if [[ $action == serve ]]; then
  # Hold the normal project lock from database startup through shutdown.
  prefix=
  if [[ $AINIGMA_DEV_MODE == range ]]; then prefix=range:; fi
  if ! timeout 15 supabase --workdir "$supabase_dir" status >/dev/null 2>&1; then
    # Supabase prints keys on startup. Keep them out of the service journal.
    timeout 600 vp run "${prefix}supabase:start" >/dev/null 2>&1 ||
      { echo "Supabase startup failed for $AINIGMA_DEV_MODE" >&2; exit 1; }
  fi
  timeout 60 vp run "${prefix}supabase:vault:local"
  set -- up
fi
if [[ $1 == down || $1 == run ]]; then compose+=(--profile setup); fi
if [[ $1 == up || $1 == run ]]; then
  # Resolve the locked dependencies in the shell. The offline builder sees
  # the registry contents, never the host's Cargo login or configuration.
  timeout 180 cargo fetch --locked --target "$(rustc --print host-tuple)"
  AINIGMA_DEV_WORKSPACE=$(cargo ainigma-workspace)
  export AINIGMA_DEV_WORKSPACE AINIGMA_DEV_WORKDIR="$PWD"
  compose+=(-f "${AINIGMA_RUST_COMPOSE:?use nix develop}")
fi
if [[ $1 != up && $1 != register ]]; then exec "${compose[@]}" "$@"; fi

# An older detached stack may still depend on its credential volumes.
readers=$(timeout 10 podman ps -q --filter volume="${COMPOSE_PROJECT_NAME}_sandbox-worker-credential" \
  --filter volume="${COMPOSE_PROJECT_NAME}_ingress-credential" \
  --filter volume="${COMPOSE_PROJECT_NAME}_api-credential" \
  --filter volume="${COMPOSE_PROJECT_NAME}_builder-credential")
if [[ -n $readers ]]; then
  echo "Stop the workers using the legacy credential volumes before registration" >&2
  exit 1
fi

mkdir "${AINIGMA_DEV_CREDENTIALS_DIR:?use infra/dev/podman.sh}"
if [[ $(stat -f -c %T "$AINIGMA_DEV_CREDENTIALS_DIR") != tmpfs ]]; then
  echo "Worker credentials require a tmpfs-backed XDG_RUNTIME_DIR" >&2
  exit 1
fi
# Resolve both loopback endpoints and the public key from one CLI project.
settings=$(timeout 15 supabase --workdir "$supabase_dir" status -o json | jq -er --arg action "$1" '
  (.DB_URL | capture("^postgresql://postgres:[^@]*@127[.]0[.]0[.]1:(?<port>[0-9]+)/postgres$").port) as $port |
  if $action == "register" then $port else
    select(.API_URL | test("^http://127[.]0[.]0[.]1:[0-9]+$")) |
    [$port, .API_URL, .PUBLISHABLE_KEY] | @tsv
  end')
IFS=$'\t' read -r AINIGMA_DEV_DATABASE_PORT RANGE_SUPABASE_URL RANGE_PUBLISHABLE_KEY <<<"$settings"
export AINIGMA_DEV_DATABASE_PORT RANGE_SUPABASE_URL RANGE_PUBLISHABLE_KEY
if [[ $AINIGMA_DEV_MODE == teaching ]]; then
  : "${AINIGMA_DEV_OFFERING:?provide a teaching offering}"
else
  export AINIGMA_DEV_CHALLENGE_SOCKET=/run/ainigma-challenge/worker/relay.sock
fi

if [[ $1 == up && $AINIGMA_DEV_MODE == range ]]; then
  if [[ -z ${AINIGMA_DEV_SUPABASE_DIR:-} ]]; then
    source infra/dev/range-owner.sh
    # The harness runs on this host. Never mount its executable or home in the API.
    export RANGE_CODEX_AVAILABLE=0
    if type -P codex >/dev/null; then export RANGE_CODEX_AVAILABLE=1; fi
    export RANGE_ORIGIN=http://localhost:55410 RANGE_LISTEN=127.0.0.1:55400
    if [[ -v RANGE_COMPATIBLE_FILE ]]; then
      # The API atomically replaces endpoint state beside the configuration.
      # Mount that private directory only, never its parent or a symlink.
      if [[ ! -f $RANGE_COMPATIBLE_FILE || $(realpath -e -- "$RANGE_COMPATIBLE_FILE") != "$RANGE_COMPATIBLE_FILE" ]]; then
        echo "RANGE_COMPATIBLE_FILE must be the absolute path to a regular file, without symlinks" >&2
        exit 2
      fi
      AINIGMA_DEV_COMPATIBLE_DIR=$(dirname -- "$RANGE_COMPATIBLE_FILE")
      if [[ $AINIGMA_DEV_COMPATIBLE_DIR == "$HOME" || $(stat -c %u:%a "$AINIGMA_DEV_COMPATIBLE_DIR") != "$UID:700" ]]; then
        echo "Use a dedicated private directory (mode 0700) for RANGE_COMPATIBLE_FILE" >&2
        exit 2
      fi
      export AINIGMA_DEV_COMPATIBLE_DIR AINIGMA_DEV_COMPATIBLE_NAME=${RANGE_COMPATIBLE_FILE##*/}
      compose+=(-f infra/dev/compatible.yaml)
    fi
  fi
  export AINIGMA_DEV_INGRESS_PORT=31338 AINIGMA_DEV_GUEST_PORT=8080
  : "${RANGE_PUBLISHABLE_KEY:?missing Supabase publishable key}"
  AINIGMA_DEV_BUILD_PATH="$(dirname "$(realpath "$(command -v nix)")"):$(dirname "$(command -v jq)")"
  export AINIGMA_DEV_BUILD_PATH
  AINIGMA_CHALLENGE_ROOT=$(realpath -e "${AINIGMA_CHALLENGE_ROOT:-tracks/ainigma-challenges}")
  [[ -d $AINIGMA_CHALLENGE_ROOT && $AINIGMA_CHALLENGE_ROOT != / ]] || exit 2
  export AINIGMA_CHALLENGE_ROOT
  mkdir -p "${AINIGMA_DEV_TLS_DIR:?}"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc -days 2 \
    -subj '/CN=*.targets.test' -addext 'subjectAltName=DNS:*.targets.test' \
    -keyout "$AINIGMA_DEV_TLS_DIR/gateway-key.pem" -out "$AINIGMA_DEV_TLS_DIR/gateway.pem"
  printf 'Range gateway certificate at %s/gateway.pem\n' "$AINIGMA_DEV_TLS_DIR"
fi

# One runtime image serves both setup jobs and the workers. Keep setup
# separate so podman-compose cannot restart completed jobs as dependencies.
timeout 600 "${compose[@]}" --profile setup build register
if [[ $1 == up ]]; then
  timeout 600 "${compose[@]}" --profile setup run --rm --no-deps -T build </dev/null
fi

printf '%s\0' "${AINIGMA_DEV_ADMIN_PASSWORD:-postgres}" |
  timeout 60 "${compose[@]}" --profile setup run --rm --no-deps -T register
if [[ $1 == register ]]; then exit 0; fi
shift
if [[ $action == serve ]]; then
  trap 'exit 0' TERM INT
  trap 'timeout 90 "${compose[@]}" down --timeout 45' EXIT
  timeout 120 "${compose[@]}" up --no-build -d
  "${compose[@]}" logs -f &
  if [[ $AINIGMA_DEV_MODE == teaching ]]; then
    port=4323
    PUBLIC_SUPABASE_URL=$RANGE_SUPABASE_URL PUBLIC_SUPABASE_PUBLISHABLE_KEY=$RANGE_PUBLISHABLE_KEY vp run dev:web &
  else
    # The range console and Rust watcher run as Compose services.
    port=55410
  fi
  for attempt in {1..100}; do
    if curl -fsS --max-time 2 "http://127.0.0.1:$port/" >/dev/null 2>&1 &&
       [[ $AINIGMA_DEV_MODE == teaching ||
          $(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$port/v1/session") == 401 ]]; then
      systemd-notify --ready --status="http://localhost:$port"
      break
    fi
    (( attempt < 100 )) || { echo "Web server unavailable on $port" >&2; exit 1; }
    sleep 0.5
  done
  # Let the TERM trap run before errexit handles an interrupted wait.
  wait -n || exit $?
  exit 0
fi
exec "${compose[@]}" up --no-build "$@"
