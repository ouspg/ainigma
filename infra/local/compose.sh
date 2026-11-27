#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly repository_root
readonly compose_file="${repository_root}/compose.local.yaml"
readonly supabase_project_id="supabase"
readonly supabase_network_name="supabase_network_${supabase_project_id}"
readonly orbstack_machine_name="${AINIGMA_ORBSTACK_MACHINE:-ainigma-worker}"
image_builder_ready=false
nix_system=""

usage() {
  cat <<'EOF'
Usage: infra/local/compose.sh <command> [--external-worker]

Commands:
  up              Start Supabase CLI, Nginx, and optional workers
  down            Remove only Ainigma Compose services
  reset           Reset the Supabase CLI local database
  status          Show Compose and Supabase status
  logs            Follow Compose logs
  config          Validate and print resolved Compose configuration

Options:
  --external-worker  Build and run the external-access worker image with
                     Nix for Docker's Linux target platform.
                     Decrypts credentials in memory via SOPS if not already set.
  --secrets <path>   Path to encrypted SOPS file for external worker
                     (default: infra/nix/secrets/workers/staging/data/ainigma_external_access_worker_staging.yaml)

The sandbox and ingress workers intentionally remain native Linux processes:
they require SmolVM/Podman access that a normal Compose container cannot
provide safely.
EOF
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "required command not found: $1"
}

load_compose_environment() {
  AINIGMA_SUPABASE_NETWORK="${supabase_network_name}"
  export AINIGMA_SUPABASE_NETWORK
}

compose() {
  docker compose --project-directory "${repository_root}" --file "${compose_file}" "$@"
}

supabase() {
  (
    cd "${repository_root}"
    vp exec supabase "$@"
  )
}

run_orb_noninteractive() {
  # Keep OrbStack from allocating a PTY: its PTY transport can merge the
  # remote command's stderr into stdout, corrupting streamed image archives.
  # Forward diagnostics through a pipe so they remain visible on the host.
  orb "$@" </dev/null 2> >(cat >&2)
}

supabase_container_names() {
  docker ps \
    --filter "label=com.supabase.cli.project=${supabase_project_id}" \
    --format '{{.Names}}'
}

container_on_supabase_network() {
  local container="$1"

  docker network inspect "${supabase_network_name}" \
    --format '{{range .Containers}}{{println .Name}}{{end}}' \
    | grep -Fxq "${container}"
}

verify_supabase_network() {
  local container
  local containers
  local owner
  local missing=()

  owner="$(docker network inspect "${supabase_network_name}" \
    --format '{{index .Labels "com.supabase.cli.project"}}' 2>/dev/null)" \
    || fail "Supabase CLI network ${supabase_network_name} does not exist"
  [[ "${owner}" == "${supabase_project_id}" ]] \
    || fail "network ${supabase_network_name} is not owned by Supabase CLI project ${supabase_project_id}"

  containers="$(supabase_container_names)"
  while IFS= read -r container; do
    [[ -n "${container}" ]] || continue
    if ! container_on_supabase_network "${container}"; then
      missing+=("${container}")
    fi
  done <<<"${containers}"

  if ((${#missing[@]} > 0)); then
    fail "Supabase CLI containers are not attached to ${supabase_network_name}: ${missing[*]}"
  fi
}

ensure_supabase_running() {
  supabase start >/dev/null
  verify_supabase_network
}

docker_target_platform() {
  local platform="${DOCKER_DEFAULT_PLATFORM:-}"
  local docker_platform

  if [[ -z "${platform}" ]]; then
    docker_platform="$(docker info --format '{{.OSType}}/{{.Architecture}}')" \
      || fail "could not determine the active Docker engine platform"
    platform="${docker_platform}"
  fi

  case "${platform}" in
    linux/amd64|linux/amd64/*)
      printf 'linux/amd64\n'
      ;;
    linux/arm64|linux/arm64/*|linux/aarch64|linux/aarch64/*)
      printf 'linux/arm64\n'
      ;;
    *)
      fail "unsupported Docker target platform '${platform}'; expected linux/amd64 or linux/arm64"
      ;;
  esac
}

nix_system_for_platform() {
  case "$1" in
    linux/amd64) printf 'x86_64-linux\n' ;;
    linux/arm64) printf 'aarch64-linux\n' ;;
    *) fail "unsupported normalized Docker platform: $1" ;;
  esac
}

prepare_image_builder() {
  [[ "${image_builder_ready}" == true ]] && return
  case "$(uname -s)" in
    Darwin)
      require_command orb
      "${repository_root}/infra/local/orbstack-worker.sh" create
      ;;
    Linux) ;;
    *) fail 'local Nix images require macOS with OrbStack or Linux' ;;
  esac
  image_builder_ready=true
}

build_image_loader() {
  local attribute="$1"
  local reference="path:${repository_root}#packages.${nix_system}.${attribute}"

  case "$(uname -s)" in
    Darwin)
      run_orb_noninteractive -m "${orbstack_machine_name}" -u root \
        nix --extra-experimental-features 'nix-command flakes' build \
        --no-link --print-out-paths --no-write-lock-file \
        "path:/mnt/mac${repository_root}#packages.${nix_system}.${attribute}"
      ;;
    Linux)
      nix build --no-link --print-out-paths --no-write-lock-file "${reference}"
      ;;
  esac
}

stream_image() {
  local loader="$1"

  if [[ "$(uname -s)" == Darwin ]]; then
    run_orb_noninteractive -m "${orbstack_machine_name}" -u root "${loader}"
  else
    "${loader}"
  fi
}

load_nix_image() {
  local image="$1"
  local loader_attribute="$2"
  local current
  local expected
  local loader

  expected="$(nix eval --raw --no-write-lock-file \
    "path:${repository_root}#packages.${nix_system}.${loader_attribute}.cacheKey")"
  current="$(docker image inspect --format \
    '{{index .Config.Labels "org.ainigma.nix-image"}}' "${image}" 2>/dev/null || true)"
  if [[ "${current}" == "${expected}" ]]; then
    printf 'Using cached %s\n' "${image}"
    return
  fi

  printf 'Building %s with Nix...\n' "${image}"
  prepare_image_builder
  loader="$(build_image_loader "${loader_attribute}")"
  stream_image "${loader}" | docker load
  current="$(docker image inspect --format \
    '{{index .Config.Labels "org.ainigma.nix-image"}}' "${image}")"
  [[ "${current}" == "${expected}" ]] \
    || fail "loaded ${image} does not contain the expected Nix package"
}

main() {
  local command="${1:-}"
  local external_worker=false
  local secrets_file="${SOPS_SECRETS_FILE:-${repository_root}/infra/nix/secrets/workers/staging/data/ainigma_external_access_worker_staging.yaml}"
  [[ -n "${command}" ]] || { usage; exit 2; }
  shift

  while (($#)); do
    case "$1" in
      --external-worker) external_worker=true ;;
      --secrets)
        shift
        [[ $# -gt 0 ]] || fail "missing argument for --secrets"
        secrets_file="$1"
        ;;
      -h|--help) usage; exit 0 ;;
      *) fail "unknown option: $1" ;;
    esac
    shift
  done

  if [[ "${external_worker}" == true && -z "${AINIGMA_SOPS_ACTIVE:-}" ]]; then
    if [[ -z "${GITHUB_TOKEN:-}" && -z "${GITHUB_APP_CLIENT_ID:-}" && -z "${GITHUB_APP_PRIVATE_KEY:-}" ]]; then
      if [[ -f "${secrets_file}" ]]; then
        require_command sops
        if [[ -z "${SOPS_AGE_KEY_FILE:-}" ]]; then
          if [[ -f "${HOME}/.config/sops/age/ainigma/staging/ainigma-recover.txt" ]]; then
            export SOPS_AGE_KEY_FILE="${HOME}/.config/sops/age/ainigma/staging/ainigma-recover.txt"
          elif [[ -f "${HOME}/.config/sops/age/keys.txt" ]]; then
            export SOPS_AGE_KEY_FILE="${HOME}/.config/sops/age/keys.txt"
          fi
        fi
        export AINIGMA_SOPS_ACTIVE=1
        printf -v sops_cmd '%q ' "$0" "${command}" --external-worker --secrets "${secrets_file}"
        exec sops exec-env --same-process "${secrets_file}" "exec ${sops_cmd}"
      fi
    fi
  fi

  require_command docker
  require_command nix
  require_command vp
  load_compose_environment

  local docker_platform
  docker_platform="$(docker_target_platform)"
  nix_system="$(nix_system_for_platform "${docker_platform}")"
  export DOCKER_DEFAULT_PLATFORM="${docker_platform}"

  case "${command}" in
    up)
      ensure_supabase_running
      load_nix_image ainigma-front:latest front-nginx-local-image
      if [[ "${external_worker}" == true ]]; then
        load_nix_image ainigma-external-access-worker:latest external-access-worker-local-image
        compose --profile external-worker up --detach
      else
        compose up --detach
      fi
      printf 'Ainigma web:      http://127.0.0.1:8080\n'
      printf 'Supabase via edge: http://127.0.0.1:8000\n'
      printf 'Challenge ingress: 127.0.0.1:31337 -> host.docker.internal:31338\n'
      ;;
    config)
      if [[ "${external_worker}" == true ]]; then
        compose --profile external-worker config
      else
        compose config
      fi
      ;;
    down)
      compose --profile external-worker down --remove-orphans
      ;;
    reset)
      supabase db reset --local --yes
      verify_supabase_network
      ;;
    status)
      compose --profile external-worker ps
      supabase status
      ;;
    logs)
      compose --profile external-worker logs --follow
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
}

main "$@"
