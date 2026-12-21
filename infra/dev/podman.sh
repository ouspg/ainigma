#!/usr/bin/env bash
# A private, temporary Podman API socket shared only with the local worker UID.
# Supabase and Compose expect the Docker-compatible API address in DOCKER_HOST.
set -euo pipefail
umask 077
test "$(podman info --format '{{.Host.Security.Rootless}}')" = true
run=$(mktemp -d "${XDG_RUNTIME_DIR:?}/ainigma-dev.XXXXXXXX")
export AINIGMA_DEV_PODMAN_SOCKET="$run/engine.sock"
export AINIGMA_DEV_TLS_DIR="$run/tls"
export AINIGMA_DEV_CREDENTIALS_DIR="$run/credentials"
export DOCKER_HOST="unix://$AINIGMA_DEV_PODMAN_SOCKET" DOCKER_CONFIG="$run"
if [[ ${1:-} == --loopback ]]; then
  # Apply only to this Podman service and its children.
  printf '[network]\ndefault_host_ips = ["127.0.0.1"]\n' >"$run/containers.conf"
  export CONTAINERS_CONF_OVERRIDE="$run/containers.conf"
  shift
fi
# The mapped sandbox UID must traverse the engine's temporary mount parent.
# Nix sets TMPDIR to a directory accessible only to the shell owner.
export TMPDIR=/tmp
env -u NOTIFY_SOCKET -u AINIGMA_DEV_ADMIN_PASSWORD podman system service --time=0 "$DOCKER_HOST" >"$run/service.log" 2>&1 &
engine=$!
close_socket() {
  kill "$engine" 2>/dev/null || true
  wait "$engine" || true
  rm -rf -- "$run"
}
trap close_socket EXIT
for _ in {1..100}; do
  if [[ -S $AINIGMA_DEV_PODMAN_SOCKET ]]; then break; fi
  kill -0 "$engine"
  sleep 0.1
done
podman unshare setfacl -m u:621:rw "$AINIGMA_DEV_PODMAN_SOCKET"
if [[ $1 == --supervise ]]; then
  # Let Compose stop its workers before the private socket disappears.
  shift
  "$@" &
  stack=$!
  trap 'kill -TERM "$stack" 2>/dev/null || true; wait "$stack"; exit 0' TERM
  wait "$stack" || exit $?
else
  "$@"
fi
