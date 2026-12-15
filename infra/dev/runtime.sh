#!/usr/bin/env bash
# Entry point of the dev runtime image; see README.md.
set -euo pipefail

readonly bin_dir=/opt/ainigma/bin
readonly credential_dir=/run/ainigma-dev/credential
readonly worker_login=ainigma_instance_worker_dev
readonly ingress_login=ainigma_ingress_dev
readonly builder_login=ainigma_artifact_builder_dev
readonly api_login=ainigma_range_api_dev

die() {
  echo "ainigma-dev: $*" >&2
  exit 1
}

check_login() {
  PGPASSWORD="$2" psql -XqwAt -U "$1" -c '' || die "database login failed for $1"
}

# Accept only the old generator's exact output, and only a password that
# authenticates to this project's existing login. Never rotate on mismatch.
legacy_secret() {
  local file=/legacy/$1 value
  [[ ! -L $file ]] || die "unexpected symlink at $file"
  [[ -e $file ]] || return 0
  [[ -f $file && $(stat -c %s "$file") == 64 ]] || die "invalid credential in $file"
  value=$(<"$file")
  [[ $value =~ ^[0-9a-f]{64}$ ]] || die "invalid credential in $file"
  if [[ -n ${2:-} ]]; then check_login "$2" "$value"; fi
  printf %s "$value"
}

register() {
  umask 077
  local admin_password file
  local -a credentials=(sandbox-worker/password ingress/password)
  IFS= read -r -d '' admin_password || die "missing registration password on stdin"
  [[ $(stat -f -c %T /credentials) == tmpfs ]] || die "credential output must be on tmpfs"
  export PGHOST="$AINIGMA_DEV_DATABASE_HOST" PGPORT="$AINIGMA_DEV_DATABASE_PORT" PGDATABASE=postgres
  export PGCONNECT_TIMEOUT=5 PGSSLMODE=disable PGREQUIREAUTH=scram-sha-256,md5
  if [[ $AINIGMA_DEV_MODE == range ]]; then
    [[ -z ${AINIGMA_DEV_OFFERING:-} ]] || die "range workers cannot serve a teaching offering"
    mkdir /credentials/{builder,api}
    AINIGMA_DEV_API_PASSWORD=$(legacy_secret api/password "$api_login")
    AINIGMA_DEV_BUILDER_PASSWORD=$(legacy_secret builder/password "$builder_login")
    AINIGMA_DEV_BUILDER_SALT=$(legacy_secret builder/salt)
    if [[ -n $AINIGMA_DEV_BUILDER_SALT && -z $AINIGMA_DEV_BUILDER_PASSWORD ]]; then
      die "cannot import the builder salt without the original builder password"
    fi
    export AINIGMA_DEV_API_PASSWORD AINIGMA_DEV_BUILDER_PASSWORD AINIGMA_DEV_BUILDER_SALT
    credentials+=(api/password builder/salt builder/password)
  elif [[ $AINIGMA_DEV_MODE == teaching ]]; then
    : "${AINIGMA_DEV_OFFERING:?set the route key or ID of the offering the sandbox worker serves}"
  else
    die "expected teaching or range"
  fi
  # The host owns the directories for cleanup. Only the mapped service UID
  # can read the corresponding 0400 file through its private read-only mount.
  mkdir -m 0711 /credentials/{sandbox-worker,ingress}
  AINIGMA_DEV_WORKER_PASSWORD=$(legacy_secret sandbox-worker/password "$worker_login")
  AINIGMA_DEV_INGRESS_PASSWORD=$(legacy_secret ingress/password "$ingress_login")
  AINIGMA_DEV_WORKER_UID=$(id -u ainigma-sandbox-worker)
  AINIGMA_DEV_INGRESS_UID=$(id -u ainigma-ingress)
  export AINIGMA_DEV_WORKER_PASSWORD AINIGMA_DEV_INGRESS_PASSWORD \
    AINIGMA_DEV_WORKER_UID AINIGMA_DEV_INGRESS_UID
  export AINIGMA_DEV_WORKER_LOGIN=$worker_login AINIGMA_DEV_INGRESS_LOGIN=$ingress_login
  PGPASSWORD="$admin_password" psql -XqwAt -U supabase_admin --file=/register-dev-workers.sql
  unset admin_password AINIGMA_DEV_WORKER_PASSWORD AINIGMA_DEV_INGRESS_PASSWORD \
    AINIGMA_DEV_API_PASSWORD AINIGMA_DEV_BUILDER_PASSWORD AINIGMA_DEV_BUILDER_SALT

  check_login "$worker_login" "$(< /credentials/sandbox-worker/password)"
  check_login "$ingress_login" "$(< /credentials/ingress/password)"
  if [[ $AINIGMA_DEV_MODE == range ]]; then
    check_login "$builder_login" "$(< /credentials/builder/password)"
    check_login "$api_login" "$(< /credentials/api/password)"
    chmod 0400 /credentials/builder/pepper
  fi
  chown ainigma-sandbox-worker /credentials/sandbox-worker/password
  chown ainigma-ingress /credentials/ingress/password
  # The transaction committed and every login worked. A crash during cleanup
  # leaves a subset of matching legacy files that the next run can verify.
  for file in "${credentials[@]}"; do
    chmod 0400 "/credentials/$file"
    if [[ -e /legacy/$file ]]; then
      [[ $(legacy_secret "$file") == "$(< "/credentials/$file")" ]] || die "conflicting legacy $file"
      rm -- "/legacy/$file"
    fi
  done
  echo "Supabase worker registration and login checks passed"
}

# Runs one worker binary as the current user and restarts it whenever the
# build publishes a new one. SIGTERM ends only the process: the sandbox
# worker leaves its sandboxes running, and the next process adopts them.
supervise() {
  local name=$1 password binary inode status
  if [[ $name == ainigma-sandbox-worker || $name == ainigma-artifact-builder ]]; then
    [[ $(timeout 10 podman --remote --url unix:///run/ainigma-dev/podman.sock info \
      --format '{{.Host.Security.Rootless}}') == true ]] ||
      die "expected a reachable rootless Podman socket for sibling sandboxes"
  fi
  binary="$bin_dir/$name"
  if [[ $name != ainigma-range-gateway ]]; then
    local login=$2 url_variable=$3
    password=$(<"$credential_dir/password") || die "missing credential. Restart the worker stack"
    [[ $password =~ ^[0-9a-f]{64}$ ]] || die "invalid worker credential"
    export "$url_variable=postgresql://$login:$password@$AINIGMA_DEV_DATABASE_HOST:${AINIGMA_DEV_DATABASE_PORT:-5432}/postgres?sslmode=disable"
  fi
  child=
  trap 'stop' TERM INT
  while true; do
    until [[ -x $binary ]]; do
      echo "ainigma-dev: waiting for $binary; run the build service" >&2
      sleep 5 &
      wait $! || true
    done
    inode=$(stat -c %i "$binary")
    "$binary" &
    child=$!
    while kill -0 "$child" 2>/dev/null; do
      sleep 2 &
      wait $! || true
      if [[ $(stat -c %i "$binary" 2>/dev/null) != "$inode" ]]; then
        echo "ainigma-dev: new $name binary; restarting it" >&2
        terminate_child
        break
      fi
    done
    status=0
    wait "$child" || status=$?
    child=
    if [[ $(stat -c %i "$binary" 2>/dev/null) == "$inode" ]]; then
      # A superseded builder exits successfully to leave its replacement in charge.
      if [[ $name == ainigma-artifact-builder && $status == 0 ]]; then
        return 0
      fi
      echo "ainigma-dev: $name exited with status $status; restarting in 5 s" >&2
      sleep 5 &
      wait $! || true
    fi
  done
}

terminate_child() {
  # Keep the sandbox worker's longer shutdown budget for adoption and cleanup.
  local deadline=$((SECONDS + 8))
  if [[ $name == ainigma-sandbox-worker ]]; then deadline=$((SECONDS + 40)); fi
  # Drain HTTP requests (18 s) and any in-flight Vault rotation (60 s).
  if [[ $name == ainigma-range-api ]]; then deadline=$((SECONDS + 80)); fi
  kill -TERM "$child" 2>/dev/null || return 0
  while kill -0 "$child" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
      echo "ainigma-dev: forcing $name to stop after its shutdown deadline" >&2
      kill -KILL "$child" 2>/dev/null || true
      break
    fi
    sleep 0.1
  done
}

stop() {
  if [[ -n ${child:-} ]]; then terminate_child; wait "$child" || true; fi
  exit 0
}

case "${1:-}" in
  register)
    register
    ;;
  sandbox-worker)
    [[ $(id -u) == 0 ]] || die "the sandbox worker starts as root to prepare its directories"
    install -d -o ainigma-sandbox-worker -g ainigma-challenge -m 0750 \
      "$(dirname "$AINIGMA_SANDBOX_CHALLENGE_SOCKET")"
    install -d -o ainigma-sandbox-worker -g ainigma-challenge -m 0700 "$HOME" "$XDG_RUNTIME_DIR"
    AINIGMA_SANDBOX_EXPECTED_INGRESS_UID=$(id -u ainigma-ingress)
    export AINIGMA_SANDBOX_EXPECTED_INGRESS_UID
    exec setpriv --reuid=ainigma-sandbox-worker --regid=ainigma-challenge --clear-groups \
      "$0" supervise ainigma-sandbox-worker "$worker_login" AINIGMA_SANDBOX_WORKER_DATABASE_URL
    ;;
  ingress)
    exec "$0" supervise ainigma-ingress-worker "$ingress_login" AINIGMA_INGRESS_DATABASE_URL
    ;;
  artifact-builder)
    PEPPER_KEY_ID=$(<"$credential_dir/pepper")
    FLAG_SALT=$(<"$credential_dir/salt")
    [[ $FLAG_SALT =~ ^[0-9a-f]{64}$ ]] || die "invalid builder salt"
    export PEPPER_KEY_ID FLAG_SALT
    exec "$0" supervise ainigma-artifact-builder "$builder_login" DATABASE_URL
    ;;
  range-api)
    exec "$0" supervise ainigma-range-api "$api_login" RANGE_DATABASE_URL
    ;;
  range-gateway)
    exec "$0" supervise ainigma-range-gateway
    ;;
  supervise)
    shift
    supervise "$@"
    ;;
  *)
    die "unexpected service"
    ;;
esac
