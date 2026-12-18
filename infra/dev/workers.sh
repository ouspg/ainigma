#!/usr/bin/env bash
# Select the Supabase project and Compose services. Run via podman.sh.
set -euo pipefail
umask 077
# Keep the service's notify socket out of Podman startup and one-shot jobs.
# Only send readiness after the HTTP checks below succeed.
export -n NOTIFY_SOCKET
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
    compose+=(--profile range --profile console)
    ;;
  *) exit 2 ;;
esac
export COMPOSE_PROJECT_NAME=$AINIGMA_DEV_PROJECT
export AINIGMA_DEV_BUILDER_NIX="${AINIGMA_DEV_BUILDER_NIX:-${XDG_CACHE_HOME:-$HOME/.cache}/ainigma/range-builder-nix}"
if [[ -n ${AINIGMA_DEV_SUPABASE_DIR:-} ]]; then
  supabase_dir=$AINIGMA_DEV_SUPABASE_DIR
  COMPOSE_PROJECT_NAME=${supabase_dir##*/}
  [[ $COMPOSE_PROJECT_NAME =~ ^$AINIGMA_DEV_MODE-[a-z0-9-]{1,54}$ ]] || exit 2
  unset RANGE_CATALOG_OWNER
else
  compose+=(--profile watch)
  # Disposable suites hold the same lock across their detached up and down.
  exec 9>"${XDG_RUNTIME_DIR:?}/ainigma-$AINIGMA_DEV_MODE-workers.lock"
  flock -n 9 || { echo "A $AINIGMA_DEV_MODE worker stack is already running" >&2; exit 1; }
fi
compose+=(-p "$COMPOSE_PROJECT_NAME")
if [[ $# == 0 ]]; then set -- up; fi
action=$1
if [[ $AINIGMA_DEV_MODE == range && ( $action == up || $action == serve ) ]]; then
  AINIGMA_CHALLENGE_ROOT=$(realpath -e -- "${AINIGMA_CHALLENGE_ROOT:-tracks/ainigma-challenges}")
  [[ -d $AINIGMA_CHALLENGE_ROOT && $AINIGMA_CHALLENGE_ROOT != / ]] || exit 2
  git_dir="$AINIGMA_CHALLENGE_ROOT/.git"
  if [[ -L $git_dir || ( -e $git_dir && ! -d $git_dir ) ]]; then
    echo "Use a standalone track checkout for AINIGMA_CHALLENGE_ROOT. Compose only mounts that directory." >&2
    exit 2
  fi
  export AINIGMA_CHALLENGE_ROOT
  # The builder container sees only its private Nix store. Seed the exact
  # host tool paths that become its PATH, and re-seed whenever the launcher's
  # Nix or toolchain differs from the stored fingerprint.
  nix_bin=$(realpath "$(command -v nix)") || { echo "Missing nix in the development shell" >&2; exit 1; }
  jq_bin=$(realpath "$(command -v jq)") || { echo "Missing jq in the development shell" >&2; exit 1; }
  nix_path=${nix_bin%/bin/nix}
  jq_path=${jq_bin%/bin/jq}
  seed_paths=(
    "$nix_path" "$jq_path"
    "${AINIGMA_RUST_LIBC:?use nix develop}"
    "${AINIGMA_RUST_CC_LIB:?use nix develop}"
    "${AINIGMA_RUST_LIBGCC:?use nix develop}"
  )
  seed_fingerprint=$(printf '%s\n' "${seed_paths[@]}")
  seeded_marker="$AINIGMA_DEV_BUILDER_NIX/.seeded-v1"
  if [[ ! -f $seeded_marker ]] || [[ $(<"$seeded_marker") != "$seed_fingerprint" ]]; then
    mkdir -p "$AINIGMA_DEV_BUILDER_NIX"
    timeout 300 nix --extra-experimental-features 'nix-command flakes' copy --no-check-sigs \
      --to "local?root=$AINIGMA_DEV_BUILDER_NIX" \
      "${seed_paths[@]}" >/dev/null ||
      { echo "Cannot seed the private artifact-builder Nix store" >&2; exit 1; }
    printf '%s\n' "$seed_fingerprint" >"$seeded_marker.tmp"
    mv -- "$seeded_marker.tmp" "$seeded_marker"
  fi
  for path in "${seed_paths[@]}"; do
    [[ -e "$AINIGMA_DEV_BUILDER_NIX$path" ]] ||
      { echo "Private artifact-builder Nix store is missing $path" >&2; exit 1; }
  done
  export AINIGMA_DEV_BUILD_PATH="${nix_bin%/*}:${jq_bin%/*}"
fi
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
  source infra/dev/cargo-cache.sh
  AINIGMA_DEV_WORKDIR=$(pwd -P)
  AINIGMA_DEV_WORKSPACE=$(cargo_workspace_key "$AINIGMA_DEV_WORKDIR")
  export AINIGMA_DEV_WORKDIR AINIGMA_DEV_WORKSPACE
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
    # The harnesses run on this host. Never mount their executables or home in the API.
    export RANGE_CODEX_AVAILABLE=0
    if type -P codex >/dev/null; then export RANGE_CODEX_AVAILABLE=1; fi
    export RANGE_ACP_HARNESS_AVAILABLE=0
    if timeout 10 node packages/range-evaluation-runner/src/runner-cli.ts \
        --probe ainigma-acp-v2 >/dev/null 2>&1; then
      export RANGE_ACP_HARNESS_AVAILABLE=1
    fi
    export RANGE_ORIGIN=http://localhost:55410 RANGE_LISTEN=127.0.0.1:55400
  fi
  if [[ -z ${RANGE_RUNNER_TOKEN:-} ]]; then
    RANGE_RUNNER_TOKEN=$(openssl rand -hex 32)
  fi
  export RANGE_RUNNER_TOKEN
  export AINIGMA_DEV_INGRESS_PORT=31338 AINIGMA_DEV_GUEST_PORT=8080
  : "${RANGE_PUBLISHABLE_KEY:?missing Supabase publishable key}"
  : "${AINIGMA_DEV_BUILD_PATH:?missing artifact-builder PATH}"
  mkdir -p "$AINIGMA_DEV_TLS_DIR"
  chmod 700 "$AINIGMA_DEV_TLS_DIR"
  # A private development CA signs the serving leaf. The gateway serves the
  # leaf/chain; runners and tests trust only gateway-ca.pem.
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc -days 2 \
    -subj '/CN=Ainigma Range Dev Gateway CA' \
    -addext 'basicConstraints=critical,CA:TRUE' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -keyout "$AINIGMA_DEV_TLS_DIR/gateway-ca-key.pem" -out "$AINIGMA_DEV_TLS_DIR/gateway-ca.pem"
  printf '%s\n' \
    'basicConstraints=critical,CA:FALSE' \
    'keyUsage=critical,digitalSignature' \
    'extendedKeyUsage=serverAuth' \
    'subjectAltName=DNS:*.targets.test' >"$AINIGMA_DEV_TLS_DIR/gateway-leaf.ext"
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
    -subj '/CN=*.targets.test' \
    -keyout "$AINIGMA_DEV_TLS_DIR/gateway-key.pem" -out "$AINIGMA_DEV_TLS_DIR/gateway.csr"
  openssl x509 -req -in "$AINIGMA_DEV_TLS_DIR/gateway.csr" \
    -CA "$AINIGMA_DEV_TLS_DIR/gateway-ca.pem" -CAkey "$AINIGMA_DEV_TLS_DIR/gateway-ca-key.pem" \
    -set_serial "0x$(openssl rand -hex 16)" -days 2 \
    -extfile "$AINIGMA_DEV_TLS_DIR/gateway-leaf.ext" -out "$AINIGMA_DEV_TLS_DIR/gateway-leaf.pem"
  cat "$AINIGMA_DEV_TLS_DIR/gateway-leaf.pem" "$AINIGMA_DEV_TLS_DIR/gateway-ca.pem" \
    >"$AINIGMA_DEV_TLS_DIR/gateway-chain.pem"
  rm -f "$AINIGMA_DEV_TLS_DIR/gateway-ca-key.pem" "$AINIGMA_DEV_TLS_DIR/gateway-leaf.ext" \
    "$AINIGMA_DEV_TLS_DIR/gateway.csr"
  printf 'Range gateway CA at %s/gateway-ca.pem and serving chain at %s/gateway-chain.pem\n' \
    "$AINIGMA_DEV_TLS_DIR" "$AINIGMA_DEV_TLS_DIR"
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
  runner=
  # shellcheck disable=SC2329 # Invoked by the EXIT trap below.
  cleanup_serve() {
    status=$?
    if [[ -n $runner ]]; then
      kill -TERM "$runner" 2>/dev/null || true
      for _ in {1..300}; do
        kill -0 "$runner" 2>/dev/null || break
        sleep 0.1
      done
      if kill -0 "$runner" 2>/dev/null; then kill -KILL "$runner" 2>/dev/null || true; fi
      wait "$runner" 2>/dev/null || true
      # A hard-stopped runner cannot remove its private containers and networks.
      timeout 10 podman ps -aq --filter name=ainigma-proxy- 2>/dev/null |
        xargs -r timeout 10 podman rm -f >/dev/null 2>&1 || true
      timeout 10 podman network ls --format '{{.Name}}' --filter name=ainigma-run- 2>/dev/null |
        xargs -r -n1 timeout 10 podman network rm -f >/dev/null 2>&1 || true
    fi
    timeout 90 "${compose[@]}" down --timeout 45 || true
    return "$status"
  }
  trap 'exit 0' TERM INT
  trap cleanup_serve EXIT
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
      NOTIFY_SOCKET="${NOTIFY_SOCKET:?run serve through ainigma dev start}" \
        systemd-notify --ready --status="http://localhost:$port"
      break
    fi
    (( attempt < 100 )) || { echo "Web server unavailable on $port" >&2; exit 1; }
    sleep 0.5
  done
  if [[ $AINIGMA_DEV_MODE == range && -n ${RANGE_RUNNER_TOKEN:-} ]]; then
    # The trusted runner host claims queued trials with short-lived agent keys
    # leased by the API. Its ChatGPT plan subprocess needs the same restricted
    # database login as the API; keep it in the runner environment only.
    if [[ -z ${RANGE_DATABASE_URL:-} ]]; then
      range_api_credential="${AINIGMA_DEV_CREDENTIALS_DIR:?use infra/dev/podman.sh}/api/password"
      [[ -r $range_api_credential ]] ||
        { echo "Missing API credential. Restart the range stack." >&2; exit 1; }
      range_api_password=$(<"$range_api_credential")
      if [[ ! $range_api_password =~ ^[0-9a-f]{64}$ ]]; then
        echo "Invalid API credential. Restart the range stack." >&2
        exit 1
      fi
      : "${AINIGMA_DEV_DATABASE_PORT:?missing database port}"
      RANGE_DATABASE_URL="postgresql://ainigma_range_api_dev:$range_api_password@127.0.0.1:$AINIGMA_DEV_DATABASE_PORT/postgres"
      unset range_api_password
    fi
    : "${RANGE_CATALOG_OWNER:?missing catalog owner}"
    range_api_bin="${RANGE_API_BIN:-${CARGO_TARGET_DIR:?use nix develop}/debug/ainigma-range-api}"
    [[ $range_api_bin == /* && -x $range_api_bin ]] ||
      { echo "Missing trusted range API binary for the runner" >&2; exit 1; }
    RANGE_API_BIN="$range_api_bin" RANGE_DATABASE_URL="$RANGE_DATABASE_URL" \
      RANGE_RUNNER_API_PORT=55400 RANGE_RUNNER_TOKEN="$RANGE_RUNNER_TOKEN" \
      node packages/range-evaluation-runner/src/runner-cli.ts \
      --service --podman --poll-interval-ms 2000 \
      --ca "$AINIGMA_DEV_TLS_DIR/gateway-ca.pem" \
      --proxy-bin "${CARGO_TARGET_DIR:?use nix develop}/debug/ainigma-range-proxy" &
    runner=$!
  fi
  # Let the TERM trap run before errexit handles an interrupted wait.
  wait -n || exit $?
  exit 0
fi
exec "${compose[@]}" up --no-build "$@"
