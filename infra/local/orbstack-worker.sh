#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly repository_root
readonly machine_name="${AINIGMA_ORBSTACK_MACHINE:-ainigma-worker}"
readonly guest_config_dir="/etc/ainigma-local-worker"
readonly guest_secret_dir="/var/lib/ainigma-local-worker"

usage() {
  printf '%s\n' \
    'Usage: infra/local/orbstack-worker.sh <command>' \
    '' \
    'Commands:' \
    '  create   Create or start the OrbStack NixOS machine' \
    '  up       Start local Compose, then deploy and start both workers' \
    '  deploy   Deploy and start both workers; local Supabase must be running' \
    '  status   Show the machine and worker service status' \
    '  logs     Follow both worker journals' \
    '  stop     Stop only the worker machine' \
    '' \
    'up and deploy require AINIGMA_LOCAL_INGRESS_DATABASE_URL and' \
    'AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL. Both must use the dedicated' \
    'local roles and docker.orb.internal:54322.'
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "required command not found: $1"
}

machine_exists() {
  orb list --quiet | grep -Fxq "${machine_name}"
}

wait_for_machine() {
  local attempt
  for attempt in {1..30}; do
    orb -m "${machine_name}" true >/dev/null 2>&1 && return
    sleep 1
  done
  fail "OrbStack machine ${machine_name} did not become ready"
}

secure_orbstack_network() {
  if [[ "$(orb config get machines.expose_ports_to_lan)" != false ]]; then
    printf 'Disabling OrbStack machine port exposure to the LAN...\n'
    orb config set machines.expose_ports_to_lan false
    fail 'restart OrbStack once to apply the LAN exposure change, then rerun this command'
  fi
}

ensure_machine() {
  local image
  secure_orbstack_network
  if machine_exists; then
    orb start "${machine_name}" >/dev/null
  else
    image="$(nix eval --raw --no-write-lock-file "${repository_root}#lib.localDevelopment.orbstackImage")"
    orb create --memory 4G --cpus 4 --disk 32G "${image}" "${machine_name}"
  fi
  wait_for_machine
  orb -m "${machine_name}" test -d "/mnt/mac${repository_root}" \
    || fail "repository is not mounted in ${machine_name}"
}

validate_database_url() {
  local name="$1"
  local value="$2"

  [[ "${value}" != *$'\n'* && "${value}" != *$'\r'* && "${value}" != *$'\t'* && "${value}" != *' '* ]] \
    || fail "${name} contains whitespace and cannot be used as a systemd environment value"
  case "${value}" in
    postgres://*@docker.orb.internal:54322/*|postgresql://*@docker.orb.internal:54322/*) ;;
    *) fail "${name} must be a PostgreSQL URL using docker.orb.internal:54322" ;;
  esac
}

nixos_release() {
  local version="$1"
  [[ "${version}" =~ ^([0-9]+\.[0-9]+) ]] || fail "invalid NixOS version: ${version}"
  printf '%s\n' "${BASH_REMATCH[1]}"
}

require_secrets() {
  [[ -n "${AINIGMA_LOCAL_INGRESS_DATABASE_URL:-}" ]] \
    || fail 'AINIGMA_LOCAL_INGRESS_DATABASE_URL is required'
  [[ -n "${AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL:-}" ]] \
    || fail 'AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL is required'
  validate_database_url AINIGMA_LOCAL_INGRESS_DATABASE_URL "${AINIGMA_LOCAL_INGRESS_DATABASE_URL}"
  validate_database_url AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL "${AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL}"
}

install_guest_file() {
  local source="$1"
  local destination="$2"
  orb -m "${machine_name}" -u root install -m 0644 /dev/stdin "${destination}" <"${source}"
}

install_guest_configuration() {
  local file

  orb -m "${machine_name}" -u root install -d -m 0755 \
    "${guest_config_dir}" "${guest_config_dir}/orbstack"
  for file in configuration.nix incus.nix orbstack.nix; do
    orb -m "${machine_name}" -u root install -m 0644 \
      "/etc/nixos/${file}" "${guest_config_dir}/orbstack/${file}"
  done
  install_guest_file "${repository_root}/infra/local/orbstack-worker-flake.nix" \
    "${guest_config_dir}/flake.nix"
}

install_secret() {
  local key="$1"
  local value="$2"
  local uid="$3"
  local destination="$4"

  printf '%s=%s\n' "${key}" "${value}" \
    | orb -m "${machine_name}" -u root install -o "${uid}" -g 0 -m 0400 \
      /dev/stdin "${guest_secret_dir}/${destination}"
}

require_uid_owner() {
  local uid="$1"
  local expected="$2"
  local entry

  entry="$(orb -m "${machine_name}" getent passwd "${uid}" || true)"
  [[ -z "${entry}" || "${entry%%:*}" == "${expected}" ]] \
    || fail "OrbStack UID ${uid} is already owned by ${entry%%:*}"
}

install_secrets() {
  require_uid_owner 620 ainigma-ingress
  require_uid_owner 621 ainigma-sandbox-worker
  orb -m "${machine_name}" -u root install -d -o 0 -g 0 -m 0711 "${guest_secret_dir}"
  install_secret AINIGMA_INGRESS_DATABASE_URL \
    "${AINIGMA_LOCAL_INGRESS_DATABASE_URL}" 620 ingress.env
  install_secret AINIGMA_SANDBOX_WORKER_DATABASE_URL \
    "${AINIGMA_LOCAL_SANDBOX_WORKER_DATABASE_URL}" 621 sandbox.env
}

deploy() {
  local architecture
  local configuration
  local current_release
  local guest_repository="/mnt/mac${repository_root}"
  local target_release
  local toplevel

  require_secrets
  ensure_machine
  install_guest_configuration
  install_secrets

  orb -m "${machine_name}" timeout 3 bash -c \
    'exec 3<>/dev/tcp/docker.orb.internal/54322' \
    || fail 'local Supabase PostgreSQL is not reachable from the worker machine'

  architecture="$(orb -m "${machine_name}" uname -m)"
  case "${architecture}" in
    aarch64) configuration=ainigma-local-worker-aarch64 ;;
    x86_64) configuration=ainigma-local-worker-x86_64 ;;
    *) fail "unsupported OrbStack machine architecture: ${architecture}" ;;
  esac

  toplevel="$(orb -m "${machine_name}" -u root \
    nix --extra-experimental-features 'nix-command flakes' build \
      --no-link --print-out-paths --no-write-lock-file \
      --override-input ainigma "path:${guest_repository}" \
      "path:${guest_config_dir}#nixosConfigurations.${configuration}.config.system.build.toplevel")"
  current_release="$(nixos_release "$(orb -m "${machine_name}" nixos-version)")"
  target_release="$(nixos_release "$(orb -m "${machine_name}" cat "${toplevel}/nixos-version")")"
  orb -m "${machine_name}" -u root nix-env --profile /nix/var/nix/profiles/system --set "${toplevel}"
  if [[ "${current_release}" == "${target_release}" ]]; then
    orb -m "${machine_name}" -u root "${toplevel}/bin/switch-to-configuration" switch
  else
    printf 'Booting the worker machine into NixOS %s (was %s)...\n' \
      "${target_release}" "${current_release}"
    orb -m "${machine_name}" -u root "${toplevel}/bin/switch-to-configuration" boot
    orb stop "${machine_name}"
    orb start "${machine_name}"
    wait_for_machine
  fi
  orb -m "${machine_name}" -u root systemctl restart \
    ainigma-sandbox-worker.service ainigma-ingress-worker.service
  printf 'Challenge ingress: 127.0.0.1:31337 -> OrbStack :31338\n'
}

main() {
  local command="${1:-}"

  [[ "$(uname -s)" == Darwin ]] || fail 'this script is for a macOS OrbStack host'
  require_command orb
  require_command nix

  case "${command}" in
    create) ensure_machine ;;
    up)
      require_secrets
      secure_orbstack_network
      "${repository_root}/infra/local/compose.sh" up
      deploy
      ;;
    deploy) deploy ;;
    status)
      machine_exists || fail "OrbStack machine ${machine_name} does not exist"
      orb info "${machine_name}"
      orb -m "${machine_name}" -u root systemctl --no-pager --full status \
        ainigma-sandbox-worker.service ainigma-ingress-worker.service || true
      ;;
    logs)
      machine_exists || fail "OrbStack machine ${machine_name} does not exist"
      orb -m "${machine_name}" -u root journalctl --follow \
        --unit ainigma-sandbox-worker.service --unit ainigma-ingress-worker.service
      ;;
    stop) orb stop "${machine_name}" ;;
    -h|--help|help) usage ;;
    *) usage >&2; exit 2 ;;
  esac
}

main "$@"
