#!/usr/bin/env bash
# Run the release binaries with their exact Nix images in disposable rootless
# storage, separate from the worker stack and the developer's image cache.
set -euo pipefail
umask 077
dir=$(mktemp -d /tmp/ainigma-packaged.XXXXXXXX)
trap 'rm -rf -- "$dir"' EXIT
packages=(.#range-harness-image .#range-proxy-image)
if [[ ${1:-} != --images-only ]]; then
  packages+=(.#range-api .#range-web .#range-gateway .#range-runner .#range-proxy)
fi
nix build --out-link "$dir/result" --print-build-logs "${packages[@]}"
mkdir "$dir"/{run,home,tmp,config,runroot,root,net}
export RANGE_PACKAGED_PODMAN_BIN="$dir/podman"
cat >"$dir/podman" <<WRAPPER
#!$(type -P bash)
set -euo pipefail
export HOME=$dir/home XDG_RUNTIME_DIR=$dir/run XDG_CONFIG_HOME=$dir/config TMPDIR=$dir/tmp
unset CONTAINER_HOST DOCKER_HOST DBUS_SESSION_BUS_ADDRESS
exec $(type -P podman) --storage-driver=vfs --root=$dir/root --runroot=$dir/runroot \
  --tmpdir=$dir/tmp --network-config-dir=$dir/net --events-backend=file --cgroup-manager=cgroupfs "\$@"
WRAPPER
chmod 700 "$dir/podman"
store=$(timeout 15 "$dir/podman" info --format '{{.Host.Security.Rootless}} {{.Store.GraphRoot}}')
[[ $store == "true $dir/root" ]]
cleanup() {
  timeout 45 "$dir/podman" rm --all --force --ignore
  timeout 45 "$dir/podman" rmi --all --force
  timeout 15 "$dir/podman" system migrate
  rm -rf -- "$dir"
}
trap cleanup EXIT
release=()
cached=()
for result in "$dir"/result*; do
  path=$(readlink -f "$result")
  if [[ -d $path ]]; then
    if [[ -f $path/index.html ]]; then export RANGE_PACKAGED_UI_DIR="$path"; fi
    for component in api gateway runner proxy; do
      bin="$path/bin/ainigma-range-$component"
      if [[ -x $bin ]]; then export "RANGE_PACKAGED_${component^^}_BIN=$bin"; fi
    done
  else
    manifest="$result.manifest"
    tar -xOzf "$path" manifest.json > "$manifest"
    tag=$(jq -er '.[0].RepoTags[0]' "$manifest")
    case $tag in
      localhost/ainigma-range-harness:*) export RANGE_PACKAGED_HARNESS_IMAGE="$tag" ;;
      localhost/ainigma-range-proxy:*) export RANGE_PACKAGED_PROXY_IMAGE="$tag" ;;
      *) echo "Unexpected release image tag" >&2; exit 1 ;;
    esac
    release+=("$tag" "$manifest" "$path")
    cached+=("$tag" "$manifest" "$dir/unavailable")
  fi
done
images=infra/nix/scripts/range-runner-images.sh
PATH="$dir:$PATH" timeout 120 bash "$images" "${release[@]}"
if [[ ${1:-} != --images-only ]]; then vp run range:test:stack packaged; fi

# Simulate stale resources left by an interrupted trial and exercise the
# service's actual stop hook. Unrelated state and release images must survive.
export PATH="$dir:$PATH" RUNTIME_DIRECTORY="$dir/run"
touch "$RUNTIME_DIRECTORY/ready"
timeout 15 podman network create --internal --label io.ainigma.runner.managed=v1 interrupted
timeout 15 podman network create --internal unrelated
trial=$(timeout 30 podman create --network=interrupted --label io.ainigma.runner.managed=v1 \
  --pull=never "${RANGE_PACKAGED_HARNESS_IMAGE:?}" /bin/true)
stale=$(timeout 45 podman commit -q "$trial" localhost/ainigma-range-harness:obsolete)
other=$(timeout 45 podman commit -q --change 'LABEL io.ainigma.runner.image=unrelated' \
  "$trial" localhost/unrelated:latest)
timeout 45 bash infra/nix/scripts/range-runner-cleanup.sh
containers=$(timeout 15 podman ps -aq)
networks=$(timeout 15 podman network ls --format '{{.Name}}')
[[ ! -e $RUNTIME_DIRECTORY/ready && -z $containers ]]
grep -Fxq unrelated <<<"$networks"
if grep -Fxq interrupted <<<"$networks"; then exit 1; fi

# A warm start must not open either archive. Only the obsolete image is pruned.
timeout 45 bash "$images" "${cached[@]}"
ids=$(timeout 15 podman images --quiet --no-trunc)
grep -Fxq "sha256:$other" <<<"$ids"
if grep -Fxq "sha256:$stale" <<<"$ids"; then exit 1; fi

# A matching tag alone must not let a different image pass preflight.
harness=$(timeout 15 podman image inspect --format '{{.Id}}' "$RANGE_PACKAGED_HARNESS_IMAGE")
timeout 15 podman tag "${RANGE_PACKAGED_PROXY_IMAGE:?}" "$RANGE_PACKAGED_HARNESS_IMAGE"
timeout 120 bash "$images" "${release[@]}"
[[ $(timeout 15 podman image inspect --format '{{.Id}}' "$RANGE_PACKAGED_HARNESS_IMAGE") == "$harness" ]]

# Exercise the worker timer only inside the disposable store checked above.
# A committed image may be dangling before the worker creates its container.
export WORKDIR="$dir/builds" PODMAN_CACHE_RETENTION_HOURS=168 PODMAN_MIN_FREE_GIB=0
unset SOURCE_DATE_EPOCH
mkdir "$WORKDIR"
prune=infra/nix/scripts/podman-prune.sh
printf 'FROM scratch\nCOPY data /data\n' >"$WORKDIR/Containerfile"
build_cache_image() {
  echo "$1" >"$WORKDIR/data"
  shift
  timeout 30 podman build --network=none --quiet --iidfile "$dir/id" "$@" "$WORKDIR" >&2 &&
    cat "$dir/id"
}
old=$(build_cache_image old --timestamp 1)
recent=$(build_cache_image recent)
queued=$(build_cache_image queued --timestamp 1 --label io.ainigma.generation=queued)
timeout 15 podman network create --internal --label io.ainigma.sandbox.managed=v1 orphan
timeout 45 flock --shared "$WORKDIR" bash "$prune"
if PODMAN_MIN_FREE_GIB=1000000 timeout 45 flock --shared "$WORKDIR" bash "$prune" 2>"$dir/pressure"; then
  exit 1
fi
grep -q 'Less than 1000000 GiB free' "$dir/pressure"
timeout 15 podman image exists "$old"
timeout 45 bash "$prune"
if timeout 15 podman image exists "$old"; then exit 1; else [[ $? == 1 ]]; fi
timeout 15 podman image exists "$recent"
timeout 15 podman network exists orphan
PODMAN_CACHE_RETENTION_HOURS=0 timeout 45 bash "$prune"
if timeout 15 podman network exists orphan; then exit 1; else [[ $? == 1 ]]; fi
timeout 15 podman network exists unrelated
timeout 15 podman image exists "$queued"
