#!/usr/bin/env bash
# Simulate disk pressure, but exercise real locks and pruning in a private cache.
set -euo pipefail
source infra/dev/cargo-gc.sh
scratch=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$scratch"' EXIT
umask 077
cache="$scratch/private cache"
profile="$cache/target/debug"
session="$profile/incremental/warm"
dep="$profile/deps/libwarm.rlib"
mkdir -p "$scratch/bin" "$cache/locks" "$cache/cargo/registry" "$profile"/{.fingerprint,deps} "$session"
: >"$cache/locks/usage"
echo warm >"$dep"

# Only the measured byte counts are synthetic. Each incremental session is 256 MiB.
gib=1073741824
available=$((2 * gib))
stat() {
  [[ $1 == -f && ${!#} == "$cache" ]]
  printf '%s 1\n' "$available"
}
export PATH="$scratch/bin:$PATH" cache fixture_usage=$gib
cat >"$scratch/bin/du" <<'STUB'
#!/usr/bin/env bash
set -eu
case ${!#} in
  "$cache") echo scan >>"$cache/scans"; echo "$fixture_usage" ;;
  "$cache"/target/*/incremental/*) echo 268435456 ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$scratch/bin/du"

# Exactly 2 GiB free is healthy. A warm command skips du, but a stale check
# expires week-old sessions even without size pressure.
collect_cargo_cache "$cache" 8
touch -d '8 days ago' "$session"
collect_cargo_cache "$cache" 8
[[ $(<"$cache/scans") == scan && -d $session && -f $dep ]]
printf '%s %s\n' "$((8 * gib))" "$((EPOCHSECONDS - 301))" >"$cache/last-check"
collect_cargo_cache "$cache" 8
[[ ! -e $session && -f $dep ]]

# Automatic maintenance skips an active build. Explicit maintenance waits
# for the same lock, then ignores the warm stamp.
mkdir "$session"
touch -d '8 days ago' "$session"
exec 8<"$cache/locks/usage"
flock -s 8
collect_cargo_cache "$cache" 1
[[ -d $session ]]
(
  # Accelerate the timeout while retaining a real conflicting lease.
  flock() { [[ $1 == -w && $2 == 600 ]] && command flock -n "$3"; }
  if collect_cargo_cache "$cache" 8 --force; then exit 1; fi
) 2>"$scratch/log"
grep -q 'timed out' "$scratch/log"
collect_cargo_cache "$cache" 8 --force &
collector=$!
flock -u 8
wait "$collector"
[[ ! -e $session && -f $dep ]]

# Lowering the budget must sweep immediately. Stop at 75% after removing
# one session and one cold dependency, respecting recent reads of older files.
mkdir "$session"
cold="$profile/deps/"$'cold \nfile.rmeta'
echo cold >"$cold"
touch -d '10 days ago' "$cold"
touch -m -d '20 days ago' "$dep"
fixture_usage=$((gib + 1))
collect_cargo_cache "$cache" 1
[[ ! -e $session && ! -e $cold && -f $dep ]]

# A byte below the emergency threshold bypasses a warm stamp. Five 256 MiB
# sessions are needed to get back to at least 3 GiB free.
available=$((2 * gib - 1))
fixture_usage=$gib
mkdir "$profile"/incremental/{a,b,c,d,e,f}
collect_cargo_cache "$cache" 1
remaining=("$profile"/incremental/*)
[[ ${#remaining[@]} == 1 && -d ${remaining[0]} && -f $dep ]]

# Protect published hard links, registry files, unrecognized profiles and
# symlinks out of the cache even when all other artifacts have to go.
ln "$dep" "$profile/worker"
touch "$profile/deps/keep.d" "$cache/cargo/registry/keep.rlib"
cross="$cache/target/aarch64/release"
mkdir -p "$cross"/{.fingerprint,deps} "$scratch/outside"/{.fingerprint,deps/session} "$cache/target/other/deps"
mkdir -p "$profile/build"/{.fingerprint,deps}
touch "$profile/build/deps/keep.rlib"
touch "$cross"/deps/{test,lib.rmeta,lib.so,lib.dylib} "$scratch/outside/deps/keep.rlib" "$cache/target/other/deps/keep"
ln -s "$scratch/outside" "$cache/target/release"
ln -s "$scratch/outside/deps" "$cross/incremental"
ln -s "$scratch/outside/deps/keep.rlib" "$profile/deps/link.rlib"
collect_cargo_cache "$cache" 1 2>"$scratch/log"
grep -q 'pressure remains' "$scratch/log"
[[ -z $(ls -A "$cross/deps") && $profile/worker -ef $dep && -e $profile/deps/keep.d ]]
[[ -e $cache/cargo/registry/keep.rlib && -e $cache/target/other/deps/keep ]]
[[ -L $profile/deps/link.rlib && -e $scratch/outside/deps/keep.rlib ]]
[[ -d $scratch/outside/deps/session && -e $profile/build/deps/keep.rlib ]]

# A failed measurement must not publish a successful stamp.
rm "$cache/last-check"
unset fixture_usage
collect_cargo_cache "$cache" 1 --force 2>"$scratch/log" &
if wait "$!"; then exit 1; fi
[[ ! -e $cache/last-check ]]
ln -s "$dep" "$cache/last-check"
if collect_cargo_cache "$cache" 1 --force 2>"$scratch/log"; then exit 1; fi
[[ $(<"$dep") == warm ]]
echo 'Cargo cache cleanup tests passed.'
