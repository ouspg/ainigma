#!/usr/bin/env bash
# Sourced by the Cargo wrapper after init_cargo_cache validates the paths and budget.
collect_cargo_cache() (
  set -euo pipefail
  export LC_ALL=C
  root=$1
  gib=1073741824
  limit=$((10#$2 * gib))
  stamp=$root/last-check
  exec 9<"$root/locks/usage"
  lease=(-n)
  if [[ ${3:-} == --force ]]; then lease=(-w 600); fi
  flock "${lease[@]}" 9 || {
    # A busy lease is expected during overlapping builds. Propagate other failures.
    status=$?
    if (( status != 1 )); then exit "$status"; fi
    if [[ ${3:-} != --force ]]; then exit 0; fi
    echo "ainigma cargo: timed out waiting for cache maintenance" >&2
    exit 1
  }

  space=$(stat -f -c '%a %S' -- "$root")
  free=$((${space% *} * ${space#* }))
  if [[ -L $stamp || ( -e $stamp && ! -f $stamp ) ]]; then
    echo "ainigma cargo: unexpected cache stamp at $stamp" >&2
    exit 1
  fi
  if [[ ${3:-} != --force && -f $stamp ]] && (( free >= 2 * gib )) &&
    read -r -n 64 previous checked <"$stamp" && [[ $previous == "$limit" && $checked =~ ^[0-9]{1,12}$ ]]; then
    age=$((EPOCHSECONDS - 10#$checked))
    if (( age >= 0 && age < 300 )); then exit 0; fi
  fi

  allocated() {
    local usage
    usage=$(timeout 30 du -s -B1 -- "$1") || return
    printf '%s\n' "${usage%%[[:space:]]*}"
  }
  used=$(allocated "$root")
  needed=0
  if (( used > limit )); then needed=$((used - limit * 3 / 4)); fi
  if (( free < 2 * gib && 3 * gib - free > needed )); then needed=$((3 * gib - free)); fi

  # Profiles live under target/[<triple>/]<profile>. Never follow symlinks.
  # Keep published binaries and their hard links, fingerprints and registries.
  scan=$(mktemp "$root/locks/scan.XXXXXXXX")
  trap 'rm -f -- "$scan"' EXIT
  find "$root/target" -mindepth 1 -maxdepth 2 -type d -print0 |
    while IFS= read -r -d '' profile; do
      if [[ ! -d $profile/.fingerprint || -L $profile/.fingerprint || -d $profile/../.fingerprint ]]; then continue; fi
      if [[ -d $profile/incremental && ! -L $profile/incremental ]]; then
        find "$profile/incremental" -mindepth 1 -maxdepth 1 -type d -printf '0 %T@ %T@ 0 %p\0'
      fi
      if (( needed )) && [[ -d $profile/deps && ! -L $profile/deps ]]; then
        find "$profile/deps" -maxdepth 1 -type f -links 1 \
          \( -name '*.rlib' -o -name '*.rmeta' -o -name '*.so' -o -name '*.dylib' -o ! -name '*.*' \) \
          -printf '1 %T@ %A@ %b %p\0'
      fi
    done |
    # Sort sessions first, then dependencies by the later of last access and modification.
    awk -v RS='\0' -v ORS='\0' '{print $1, ($2 > $3 ? $2 : $3), $4, substr($0, index($0, "/"))}' |
    sort -z -k1,1n -k2,2n >"$scan"

  cutoff=$((EPOCHSECONDS - 7 * 86400))
  reclaimed=0
  dependencies=()
  while IFS= read -r -d '' record; do
    read -r kind timestamp blocks <<<"${record%%/*}"
    path=/${record#*/}
    if (( kind == 0 )); then
      if (( reclaimed >= needed && ${timestamp%%.*} >= cutoff )); then break; fi
      bytes=$(allocated "$path")
      rm -rf -- "$path"
    else
      if (( reclaimed >= needed )); then break; fi
      bytes=$((blocks * 512))
      dependencies+=("$path")
    fi
    reclaimed=$((reclaimed + bytes))
  done <"$scan"
  if (( ${#dependencies[@]} )); then printf '%s\0' "${dependencies[@]}" | xargs -0 rm --; fi
  if (( reclaimed )); then echo "ainigma cargo: reclaimed $reclaimed bytes" >&2; fi
  if (( reclaimed < needed )); then
    echo "ainigma cargo: cache pressure remains after pruning build artifacts" >&2
  fi
  printf '%s %s\n' "$limit" "$EPOCHSECONDS" >"$scan"
  mv -fT -- "$scan" "$stamp"
)
