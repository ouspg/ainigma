#!/usr/bin/env bash
# Stateful operations shared by the Just recipes. Run from the checkout root.
usage() {
  cat <<'HELP'
./ainigma dev install                              Install locked dependencies
./ainigma dev build|check|test [TARGET]             Default: all
./ainigma dev build|check|test|lint rust [CRATE]    Optional test name after CRATE
./ainigma dev check|lint|test js [PATH...]          Vite+ at the workspace root
./ainigma dev lint [all|rust|js|pulumi|cli]         Check formatting + Clippy for Rust
./ainigma dev fmt rust [CRATE] | fmt js PATH...     Write formatting changes
./ainigma dev build nix ATTRIBUTE...                Build pinned local flake outputs
./ainigma dev check nix                             Verify development shell dependencies
./ainigma dev repair nix                            Restore missing shell dependencies and verify
./ainigma dev generate [openapi|client|permissions|all]
./ainigma dev run SCRIPT [ARG...]                   Run a Vite+ task or package script
./ainigma dev exec [-C DIR] TOOL [ARG...]           Other tools in the managed environment
./ainigma dev doctor|gc                             Inspect or prune managed caches
./ainigma dev list                                  List Just recipes

Targets: rust, web (teaching, range-web, docs), range (range-web, runner, client),
         teaching, range-web, docs, runner, client, all.
Check/test also support js, publisher, offering-admin and pulumi.
Extra tests: cli, db and range-db (isolated), auth (running seeded teaching DB),
             podman-cache (isolated), e2e and packaged (require free Range ports).

./ainigma dev start|stop|restart|status|logs|watch [teaching|range|range-preview|docs|all]
./ainigma dev restart|logs [teaching|range] SERVICE
HELP
  exit "${1:-2}"
}

root=$PWD
dev_shell=.
if [[ $OSTYPE == linux* ]]; then dev_shell=.#range; fi
cache="$HOME/.cache/ainigma"
web="$cache/web"
generated="$cache/generated"
builder="${AINIGMA_DEV_BUILDER_NIX:-${XDG_CACHE_HOME:-$HOME/.cache}/ainigma/range-builder-nix}"

checkout_key() {
  key=$(printf %s "$root" | sha256sum | cut -c1-16)
}

with_podman() {
  if [[ -z ${DOCKER_HOST:-} && $(uname -s) == Linux ]]; then
    exec bash "$root/infra/dev/podman.sh" "$@"
  fi
  exec -- "$@"
}

# GC takes the global lock exclusively. Only builds of the same site serialize.
lock_site() {
  checkout_key
  local site="$web/$key/$1"
  export AINIGMA_DEV_DIST="$site/dist"
  [[ $(realpath -m "$AINIGMA_DEV_DIST") == "$AINIGMA_DEV_DIST" ]] || exit 1
  mkdir -p "$web"
  exec 7<"$web"
  flock -s -w 600 7
  mkdir -p "$site"
  exec 8<"$site"
  flock "$2" -w 600 8
}

build_site() {
  lock_site "$1" -x
  # Mirror Node's workspace and root dependency lookup during prerender and SSR.
  ln -sfnT "$root/node_modules" "$web/$key/node_modules"
  ln -sfnT "$root/$2/node_modules" "$web/$key/$1/node_modules"
  vp -C "$2" run build --outDir "$AINIGMA_DEV_DIST"
}

run_tool() {
  (( $# )) || usage
  if [[ $1 == -C ]]; then
    (( $# >= 3 )) || usage
    cd -- "$2" || exit 1
    shift 2
  fi
  if [[ $1 == supabase ]]; then with_podman "$@"; fi
  exec -- "$@"
}

run_script() {
  (( $# )) || usage
  case $1 in
    build|build:web|build:docs)
      (( $# == 1 )) || usage
      if [[ $1 == build:docs ]]; then build_site docs docs; else build_site teaching apps/web; fi
      exit ;;
    bundle:baseline|bundle:baseline:update)
      lock_site teaching -s
      exec vp -C apps/web run "$@" ;;
    sqlx:prepare|sqlx:check)
      # Fetch the database CLI only for online SQL metadata tasks.
      exec nix shell --inputs-from . nixpkgs-unstable#sqlx-cli -c vp run "$@" ;;
    test:auth|bench:auth)
      (( $# == 1 )) || usage
      if [[ -z ${DOCKER_HOST:-} && $(uname -s) == Linux ]]; then
        with_podman "$root/ainigma" dev run "$1"
      fi
      # Match the teaching server. Embed only the running local project's public settings.
      settings=$(timeout 15 supabase --workdir "${AINIGMA_AUTH_TEST_SUPABASE_WORKDIR:-$root}" status -o json |
        jq -er 'select(.API_URL | test("^http://127[.]0[.]0[.]1:[0-9]+$")) |
          select(.PUBLISHABLE_KEY | startswith("sb_publishable_")) | [.API_URL, .PUBLISHABLE_KEY] | @tsv')
      IFS=$'\t' read -r PUBLIC_SUPABASE_URL PUBLIC_SUPABASE_PUBLISHABLE_KEY <<<"$settings"
      export PUBLIC_SUPABASE_URL PUBLIC_SUPABASE_PUBLISHABLE_KEY
      build_site teaching apps/web
      exec vp -C apps/web run "$1" ;;
  esac
  case ${1#range:} in
    supabase:start|supabase:status|supabase:test|supabase:test:db|supabase:test:drift|supabase:test:plpgsql|\
    supabase:schema:sync|supabase:reset_db*|supabase:types*|supabase:vault:local|supabase:migrations:list)
      with_podman vp run "$@" ;;
  esac
  exec vp run "$@"
}

clean_cache() {
  source infra/dev/cargo-cache.sh
  init_cargo_cache
  collect_cargo_cache "$AINIGMA_RUST_CACHE" "$limit_gib" --force
  # Only expire inactive, CLI-managed Astro builds. Never prune Podman or Nix.
  if [[ -d $web && $(realpath "$web") == "$web" ]]; then
    flock -w 30 "$web" find "$web" -regextype posix-extended -mindepth 2 -maxdepth 2 \
      -type d -regex '.*/[0-9a-f]{16}/(teaching|range-web|docs)' -mmin +10080 -exec rm -rf -- {} +
  fi
}

# The profile can be intact even when a dependency is missing from disk.
# Asking Nix for the recorded paths alone doesn't detect that case.
is_store_path() {
  [[ $1 =~ ^/nix/store/[0123456789abcdfghijklmnpqrsvwxyz]{32}-[a-zA-Z0-9+._?=-]+$ ]]
}

check_nix_links() {
  local mode=${1:-check} link broken=0
  local profiles=()
  for link in .direnv/flake-profile-* .direnv/flake-inputs/*; do
    [[ -L $link ]] || continue
    if [[ ! -e $link ]]; then
      echo "Broken Nix symlink: $link" >&2
      # Let the locked flake re-create collected inputs. Never build an
      # installable supplied by a symlink in the checkout.
      if [[ $mode == repair ]] && is_store_path "$(realpath -m -- "$link")"; then continue; fi
      broken=$((broken + 1))
    elif [[ $link == .direnv/flake-profile-* ]]; then
      profiles+=("$link")
    fi
  done
  if (( broken )); then
    echo "Refresh the checkout's broken direnv links." >&2
    return 1
  fi
  if (( ${#profiles[@]} )); then check_nix_outputs "$mode" "${profiles[@]}"; fi
}

check_nix_outputs() {
  local mode=$1 paths path status
  local missing=()
  shift
  paths=$(timeout 30 nix-store --query --requisites "$@") || return 1
  while IFS= read -r path; do
    if [[ ! -e $path ]]; then
      echo "Missing Nix store path: $path" >&2
      missing+=("$path")
    fi
  done <<<"$paths"
  if (( ${#missing[@]} == 0 )); then return 0; fi
  if [[ $mode == recheck ]]; then
    echo "Nix paths are still missing after repair. Give the listed paths to the store administrator." >&2
    return 1
  fi
  if [[ $mode != repair ]]; then
    echo "Found ${#missing[@]} missing Nix paths. Run './ainigma dev repair nix'." >&2
    return 1
  fi

  # Only repair absent outputs reported by Nix. Leave existing paths,
  # including dangling symlinks and derivations, to the store administrator.
  for path in "${missing[@]}"; do
    if ! is_store_path "$path" || [[ $path == *.drv || -L $path || -e $path ]]; then
      echo "Cannot safely repair $path" >&2
      return 1
    fi
  done
  timeout 600 nix build --no-link --repair "${missing[@]}" || {
    status=$?
    echo "Nix could not restore the listed paths. Ask the store administrator to restore them if repair is restricted." >&2
    return "$status"
  }
}

# Pin the current flake's shell during verification, even without direnv.
check_nix() (
  local mode=$1 scratch
  check_nix_links "$mode"
  scratch=$(mktemp -d)
  trap 'rm -rf -- "$scratch"' EXIT
  timeout 600 nix print-dev-env --no-write-lock-file --profile "$scratch/profile" "$dev_shell" >/dev/null
  if [[ $mode == repair ]]; then
    check_nix_links recheck
    # The current flake may have different dependencies from the cached shell.
    check_nix_outputs repair "$scratch/profile"
  fi
  timeout 600 nix store verify --recursive "$scratch/profile"
)

doctor() {
  local status=0
  check_nix_links || status=$?
  "$AINIGMA_JUST" --version
  cargo --version
  if [[ -x node_modules/.bin/vp ]]; then node_modules/.bin/vp --version; else echo "Missing Vite+. Run './ainigma dev install'."; fi
  supabase --version
  if [[ $(uname -s) == Linux ]]; then
    podman info --format 'Rootless Podman: {{.Host.Security.Rootless}}'
    systemctl --user show -p Version
  fi
  cache_report
  return "$status"
}

cache_report() {
  checkout_key
  echo "Cargo target $CARGO_TARGET_DIR"
  echo "Astro output $web/$key"
  echo "Builder Nix store $builder"
  for dir in "$cache"/{rust,web,cargo-target} "$builder"; do
    if [[ -d $dir ]]; then du -sh "$dir"; fi
  done
  df -h "$HOME"
}

render_openapi() {
  cargo run --locked --quiet -p ainigma-range-api --bin ainigma-range-api -- openapi |
    vp fmt --stdin-filepath cyber-range/openapi.json
}

check_contract() (
  checkout_key
  [[ $(realpath -m "$generated") == "$generated" ]] || exit 1
  mkdir -p "$generated"
  stage=$(mktemp -d "$generated/$key.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  render_openapi >"$stage/openapi.json"
  if ! diff -u cyber-range/openapi.json "$stage/openapi.json"; then
    echo "OpenAPI drift: run './ainigma dev generate openapi'." >&2
    exit 1
  fi
  mkdir -p "$stage/client/src"
  ln -s "$root/node_modules" "$stage/node_modules"
  cp cyber-range/client/generate-validators.mjs "$stage/client/generate-validators.mjs"
  vp -C cyber-range/client exec openapi-typescript "$stage/openapi.json" \
    -o "$stage/client/src/api.generated.ts"
  node "$stage/client/generate-validators.mjs"
  for file in api.generated.ts validators.generated.js; do
    if ! cmp -s "$stage/client/src/$file" "cyber-range/client/src/$file"; then
      echo "Generated range client drift in cyber-range/client/src/$file: run './ainigma dev generate client'." >&2
      exit 1
    fi
  done
)

generate_openapi() (
  tmp=$(mktemp cyber-range/.openapi.XXXXXXXX)
  trap 'rm -f -- "$tmp"' EXIT
  render_openapi >"$tmp"
  chmod 644 "$tmp"
  mv -f "$tmp" cyber-range/openapi.json
)

rust() {
  local action=$1
  shift
  # Compile against the checked-in query metadata, even with a local DATABASE_URL.
  local -x SQLX_OFFLINE=true
  local scope=(--workspace) features=(--features ainigma-sandbox-worker/dev-podman) fmt=(--all)
  if (( $# )); then
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]] || usage
    scope=(-p "$1")
    fmt=(-p "$1")
    features=()
    if [[ $1 == ainigma-sandbox-worker ]]; then features=(--features dev-podman); fi
    shift
  fi
  if (( $# )); then
    [[ $action == test && $# == 1 && $1 != -* ]] || usage
  fi
  case $action in
    fmt) cargo fmt "${fmt[@]}" ;;
    lint)
      cargo fmt "${fmt[@]}" -- --check
      cargo clippy --locked "${scope[@]}" "${features[@]}" --all-targets -- -D warnings ;;
    *) cargo "$action" --locked "${scope[@]}" "${features[@]}" "$@" ;;
  esac
}

stack() {
  checkout_key
  local action=$1 target=${2:-all}
  (( $# <= 3 )) || usage
  # Address only this checkout's units and containers, including across git worktrees.
  checkout_filter="label=com.docker.compose.project.working_dir=$root/infra/dev"
  if [[ $# == 3 || ! $target =~ ^(teaching|range|range-preview|docs|all)$ ]]; then
    [[ $action == restart || $action == logs ]] || usage
    service=${3:-$target}
    [[ $service =~ ^(ingress|sandbox-worker|artifact-builder|range-api|range-gateway)$ ]] || usage
    filters=(--filter "$checkout_filter"
             --filter "label=com.docker.compose.service=$service")
    if [[ $# == 3 ]]; then
      case $target in
        teaching) filters+=(--filter label=com.docker.compose.project=ainigma-dev) ;;
        range) filters+=(--filter label=com.docker.compose.project=ainigma-range-dev) ;;
        *) usage ;;
      esac
    fi
    container=$(podman ps "${filters[@]}" --format '{{.ID}} {{.Label "com.docker.compose.project"}}' |
      awk '$2 == "ainigma-dev" || $2 == "ainigma-range-dev" {print $1}')
    [[ -n $container && $container != *$'\n'* ]] || { echo "Expected one running $service in this checkout" >&2; exit 1; }
    if [[ $action == logs ]]; then exec podman logs --tail 100 "$container"; fi
    exec podman restart "$container"
  fi

  stacks=("$target")
  if [[ $target == all ]]; then stacks=(range teaching docs); fi
  for stack in "${stacks[@]}"; do
    unit="ainigma-$key-$stack.service"
    case $action in
      status)
        state=$(systemctl --user is-active "$unit" || :)
        if [[ $state == inactive && $stack =~ ^(teaching|range)$ ]]; then
          # A foreground or pre-CLI stack can already own this checkout's ports.
          project=ainigma-dev
          if [[ $stack == range ]]; then project=ainigma-range-dev; fi
          containers=$(podman ps --filter "$checkout_filter" \
            --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')
          if [[ -n $containers ]]; then state="Compose containers running outside the CLI unit"; fi
        fi
        printf '%s %s\n' "$stack" "$state" ;;
      logs) journalctl --user -u "$unit" -n 100 --no-pager ;;
      stop) if systemctl --user show -p LoadState --value "$unit" | grep -qx loaded; then systemctl --user stop "$unit"; fi ;;
      restart)
        if [[ $target == all ]] && ! systemctl --user is-active -q "$unit"; then continue; fi
        systemctl --user restart "$unit" ;;
      start|watch)
        if systemctl --user is-active -q "$unit"; then continue; fi
        command=(bash infra/dev/podman.sh --supervise bash infra/dev/workers.sh "$stack" serve)
        ready=(--service-type=notify -p NotifyAccess=all -p KillMode=mixed -p TimeoutStartSec=2400)
        stop_timeout=100
        if [[ $stack == docs ]]; then command=(vp run dev:docs); ready=(--service-type=exec); fi
        if [[ $stack == range-preview ]]; then
          command=(bash infra/dev/podman.sh --loopback --supervise bash infra/dev/test-supabase.sh range-preview)
          ready+=(-p UMask=0077 -p LimitCORE=0)
          stop_timeout=180
        fi
        if [[ $stack == range && -v RANGE_RUNNER_CONCURRENCY ]]; then
          ready+=(--setenv=RANGE_RUNNER_CONCURRENCY)
        fi
        systemd-run --user --collect --unit="$unit" --working-directory="$root" "${ready[@]}" \
          -p "TimeoutStopSec=$stop_timeout" --setenv=PATH \
          --setenv="AINIGMA_DEV_OFFERING=${AINIGMA_DEV_OFFERING:-test-course-a-test-course-a-local}" \
          --setenv="AINIGMA_CHALLENGE_ROOT=${AINIGMA_CHALLENGE_ROOT:-$root/tracks/ainigma-challenges}" \
          "$(command -v nix)" develop .#range --no-write-lock-file -c "${command[@]}" ;;
    esac
  done
  if [[ $action == watch ]]; then exec journalctl --user -f -u "ainigma-$key-${target/all/*}.service"; fi
}
