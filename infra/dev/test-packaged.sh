#!/usr/bin/env bash
# Run the release binaries with their exact Nix images in disposable rootless
# storage, separate from the worker stack and the developer's image cache.
set -euo pipefail
umask 077
dir=$(mktemp -d /tmp/ainigma-packaged.XXXXXXXX)
trap 'rm -rf -- "$dir"' EXIT
nix build --out-link "$dir/result" --print-build-logs \
  .#range-api .#range-web .#range-gateway .#range-runner .#range-proxy .#range-harness-image .#range-proxy-image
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
for result in "$dir"/result*; do
  path=$(readlink -f "$result")
  if [[ -d $path ]]; then
    if [[ -f $path/index.html ]]; then export RANGE_PACKAGED_UI_DIR="$path"; fi
    for component in api gateway runner proxy; do
      bin="$path/bin/ainigma-range-$component"
      if [[ -x $bin ]]; then export "RANGE_PACKAGED_${component^^}_BIN=$bin"; fi
    done
  else
    tag=$(tar -xOzf "$path" manifest.json | jq -er '.[0].RepoTags[0]')
    case $tag in
      localhost/ainigma-range-harness:*) export RANGE_PACKAGED_HARNESS_IMAGE="$tag" ;;
      localhost/ainigma-range-proxy:*) export RANGE_PACKAGED_PROXY_IMAGE="$tag" ;;
      *) echo "Unexpected release image tag" >&2; exit 1 ;;
    esac
    timeout 90 "$dir/podman" load -qi "$path"
  fi
done
vp run range:test:stack packaged

# Simulate stale resources left by an interrupted trial and exercise the
# service's actual stop hook. Unrelated network state must survive.
export PATH="$dir:$PATH" RUNTIME_DIRECTORY="$dir/run"
touch "$RUNTIME_DIRECTORY/ready"
timeout 15 podman network create --internal --label io.ainigma.runner.managed=v1 interrupted
timeout 15 podman network create --internal unrelated
timeout 30 podman create --network=interrupted --label io.ainigma.runner.managed=v1 \
  --pull=never "${RANGE_PACKAGED_HARNESS_IMAGE:?}" /bin/true
timeout 45 bash infra/nix/scripts/range-runner-cleanup.sh
containers=$(timeout 15 podman ps -aq)
images=$(timeout 15 podman images -q)
networks=$(timeout 15 podman network ls --format '{{.Name}}')
[[ ! -e $RUNTIME_DIRECTORY/ready && -z $containers && -z $images ]]
grep -Fxq unrelated <<<"$networks"
if grep -Fxq interrupted <<<"$networks"; then exit 1; fi
