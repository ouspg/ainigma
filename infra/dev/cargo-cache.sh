#!/usr/bin/env bash
# Shared by the Cargo entry point and explicit maintenance.
# shellcheck source=infra/dev/cargo-gc.sh
source "${AINIGMA_DEV_ROOT:?use ./ainigma dev}/infra/dev/cargo-gc.sh"

cache_error() {
  echo "ainigma cargo: $*" >&2
  exit 1
}

# Host Cargo and the Compose builder must use the same path for a checkout.
cargo_workspace_key() {
  printf %s "$1" | sha256sum | cut -c1-24
}

managed_path() {
  [[ ${!1-$2} == "$2" ]] || cache_error "$1 must use $2"
  export "$1=$2"
}

private_dirs() {
  local dir mode modes
  for dir in "$@"; do
    if [[ ! -e $dir ]]; then mkdir -m 700 -- "$dir" 2>/dev/null || [[ -d $dir ]]; fi
    [[ -d $dir && ! -L $dir && -O $dir ]] || cache_error "expected an owned directory at $dir"
  done
  modes=$(stat -c %a -- "$@")
  while read -r mode; do
    [[ $mode == 700 ]] || cache_error "expected private cache directories (mode 700)"
  done <<<"$modes"
}

init_cargo_cache() {
  local root=$HOME/.cache/ainigma/rust
  managed_path AINIGMA_RUST_CACHE "$root"
  managed_path CARGO_HOME "$root/cargo"
  managed_path CARGO_TARGET_DIR "$root/target"
  managed_path CARGO_BUILD_TARGET_DIR "$CARGO_TARGET_DIR"
  managed_path CARGO_BUILD_BUILD_DIR "$CARGO_TARGET_DIR"

  limit_gib=${AINIGMA_DEV_TARGET_LIMIT_GIB-8}
  if [[ ! $limit_gib =~ ^[0-9]{1,5}$ ]] || (( 10#$limit_gib < 1 || 10#$limit_gib > 65536 )); then
    cache_error 'AINIGMA_DEV_TARGET_LIMIT_GIB must be between 1 and 65536'
  fi
  [[ $(realpath -m -- "$root") == "$root" ]] || cache_error 'expected an absolute cache root without symlinks'
  if [[ ! -d ${root%/*} ]]; then mkdir -p -- "${root%/*}"; fi
  private_dirs "$root" "$CARGO_HOME" "$CARGO_TARGET_DIR" "$root/locks"
  local lock=$root/locks/usage
  if [[ ! -e $lock && ! -L $lock ]]; then (umask 077; : >>"$lock"); fi
  [[ -f $lock && ! -L $lock && -O $lock ]] || cache_error "unexpected lock at $lock"
}
