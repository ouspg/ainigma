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
else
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
fetch_crates() {
  timeout 180 cargo fetch --locked --target "$(rustc --print host-tuple)"
}
if [[ $1 == up || $1 == run ]]; then
  # Resolve the locked dependencies in the shell. The offline builder sees
  # the registry contents, never the host's Cargo login or configuration.
  fetch_crates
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
build_workers() {
  timeout 600 "${compose[@]}" --profile setup run --rm --no-deps -T build </dev/null
}
if [[ $1 == up ]]; then
  build_workers
fi

printf '%s\0' "${AINIGMA_DEV_ADMIN_PASSWORD:-postgres}" |
  timeout 60 "${compose[@]}" --profile setup run --rm --no-deps -T register
if [[ $1 == register ]]; then exit 0; fi
shift
if [[ $action == serve ]]; then
  trap 'exit 0' TERM INT
  trap 'timeout 90 "${compose[@]}" down --timeout 45' EXIT
  timeout 120 "${compose[@]}" up --no-build --pull never -d
  "${compose[@]}" logs -f &
  if [[ $AINIGMA_DEV_MODE == teaching ]]; then
    port=4323
    PUBLIC_SUPABASE_URL=$RANGE_SUPABASE_URL PUBLIC_SUPABASE_PUBLISHABLE_KEY=$RANGE_PUBLISHABLE_KEY vp run dev:web &
  else
    port=55410
    bin=$(podman volume inspect --format '{{.Mountpoint}}' "${COMPOSE_PROJECT_NAME}_bin")
    # The host console consumes the exact binary published by Compose.
    while true; do
      RANGE_API_BIN="$bin/ainigma-range-api" bash infra/dev/range-host.sh console &
      host=$!
      inotifywait -qe moved_to --include '/ainigma-range-api$' "$bin" &
      watcher=$!
      wait -n -p finished "$host" "$watcher"
      [[ $finished == "$watcher" ]] || exit 1
      kill "$host"
      wait "$host"
    done &
    vp -C apps/range-web run dev &
  fi

  # Queue edits during a build and collapse bursts from editor saves.
  inotifywait -qmre close_write,move,create,delete --format '%w%f' \
    crates .sqlx Cargo.toml Cargo.lock cyber-range/client/src/chat-guide.json |
    while IFS= read -r _; do
      while IFS= read -rt 0.3 _; do :; done
      if published=$(fetch_crates && build_workers); then
        printf '%s\n' "$published"
        # Unlike the other workers the gateway runs without a supervisor.
        if [[ $published == *'published ainigma-range-gateway'* ]]; then
          timeout 60 "${compose[@]}" restart range-gateway
        fi
      else
        echo 'Rebuild failed. Keeping the last successful binaries.' >&2
      fi
    done &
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
exec "${compose[@]}" up --no-build --pull never "$@"
