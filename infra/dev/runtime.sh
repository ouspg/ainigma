#!/usr/bin/env bash
# Entry point of the dev runtime image; see README.md.
#   register        create the worker logins and routing (root, one-shot)
#   sandbox-worker  delegate cgroups, then run the worker as its own user
#   ingress         run the ingress (started as its own user)
set -euo pipefail

readonly bin_dir=/opt/ainigma/bin
readonly credential_dir=/run/ainigma-dev/credential
readonly worker_login=ainigma_instance_worker_dev
readonly ingress_login=ainigma_ingress_dev

die() {
  echo "ainigma-dev: $*" >&2
  exit 1
}

# Prints the password stored in a credential volume, creating it once. The
# file belongs to the service that reads it; nothing else can read it.
credential() {
  local file="$1/password" owner="$2" password
  if [[ ! -s $file ]]; then
    od -An -N32 -tx1 /dev/urandom | tr -d ' \n' >"$file.new"
    mv -f "$file.new" "$file"
  fi
  chown "$owner:ainigma-challenge" "$file"
  chmod 0400 "$file"
  password=$(<"$file")
  [[ $password =~ ^[0-9a-f]{64}$ ]] || die "invalid password in $file"
  printf %s "$password"
}

register() {
  : "${AINIGMA_DEV_OFFERING:?set the route key or ID of the offering the sandbox worker serves}"
  umask 077
  AINIGMA_DEV_WORKER_PASSWORD=$(credential /credentials/sandbox-worker ainigma-sandbox-worker)
  AINIGMA_DEV_INGRESS_PASSWORD=$(credential /credentials/ingress ainigma-ingress)
  AINIGMA_DEV_WORKER_UID=$(id -u ainigma-sandbox-worker)
  AINIGMA_DEV_INGRESS_UID=$(id -u ainigma-ingress)
  export AINIGMA_DEV_WORKER_PASSWORD AINIGMA_DEV_INGRESS_PASSWORD \
    AINIGMA_DEV_WORKER_UID AINIGMA_DEV_INGRESS_UID
  export AINIGMA_DEV_WORKER_LOGIN=$worker_login AINIGMA_DEV_INGRESS_LOGIN=$ingress_login
  PGPASSWORD="$AINIGMA_DEV_ADMIN_PASSWORD" psql --no-psqlrc --quiet \
    "host=$AINIGMA_DEV_DATABASE_HOST port=5432 dbname=postgres user=supabase_admin sslmode=disable connect_timeout=5" \
    --file=/usr/local/share/ainigma-dev/register.sql
  echo "registered $worker_login and $ingress_login for offering $AINIGMA_DEV_OFFERING"
}

# Hands the container's cgroup tree to the worker user, as systemd's
# Delegate=yes does on a NixOS host, so rootless Podman can apply each
# sandbox's CPU, memory and PID limits.
delegate_cgroups() {
  local root=/sys/fs/cgroup pid
  [[ $(stat -fc %T "$root") == cgroup2fs ]] || die "cgroup v2 is required"
  # Controllers can be enabled for children only once no process is left in
  # the root itself.
  # Read the list once: it changes while processes move out.
  mkdir -p "$root/init"
  for pid in $(<"$root/cgroup.procs"); do
    echo "$pid" >"$root/init/cgroup.procs" 2>/dev/null || true
  done
  sed -e 's/[^ ]\+/+&/g' "$root/cgroup.controllers" >"$root/cgroup.subtree_control"
  chown ainigma-sandbox-worker:ainigma-challenge \
    "$root" "$root/cgroup.procs" "$root/cgroup.subtree_control" "$root/cgroup.threads"
}

# Runs one worker binary as the current user and restarts it whenever the
# build publishes a new one. SIGTERM ends only the process: the sandbox
# worker leaves its sandboxes running, and the next process adopts them.
supervise() {
  local name=$1 login=$2 url_variable=$3 password binary inode status
  binary="$bin_dir/$name"
  password=$(<"$credential_dir/password") || die "no credential; run the register service"
  export "$url_variable=postgresql://$login:$password@$AINIGMA_DEV_DATABASE_HOST:5432/postgres?sslmode=disable"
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
        kill -TERM "$child" 2>/dev/null || true
        break
      fi
    done
    status=0
    wait "$child" || status=$?
    child=
    if [[ $(stat -c %i "$binary" 2>/dev/null) == "$inode" ]]; then
      echo "ainigma-dev: $name exited with status $status; restarting in 5 s" >&2
      sleep 5 &
      wait $! || true
    fi
  done
}

stop() {
  if [[ -n ${child:-} ]]; then
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" || true
  fi
  exit 0
}

case "${1:-}" in
  register)
    register
    ;;
  sandbox-worker)
    [[ $(id -u) == 0 ]] || die "the sandbox worker container starts as root to delegate cgroups"
    delegate_cgroups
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
  supervise)
    shift
    supervise "$@"
    ;;
  *)
    die "usage: ainigma-dev register|sandbox-worker|ingress"
    ;;
esac
