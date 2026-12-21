#!/usr/bin/env bash
set -euo pipefail

prune_unused() {
  # ConfiguredTaskBuild holds this directory shared for the whole build.
  # Counting cgroup processes misses delegated children and races new jobs.
  if [[ -n $WORKDIR ]]; then
    exec 9<"$WORKDIR"
    flock --exclusive --nonblock --conflict-exit-code 200 9 || {
      status=$?
      if (( status != 200 )); then exit "$status"; fi
      echo "Artifact build in progress, skipping Podman prune"
      return
    }
  fi

  local age=()
  if (( PODMAN_CACHE_RETENTION_HOURS > 0 )); then
    age=(--filter "until=${PODMAN_CACHE_RETENTION_HOURS}h")
  fi
  # Only dangling images. A committed generation waiting for its first
  # container still needs its image. Retirement requires database evidence.
  podman --remote=false image prune --force --filter 'label!=io.ainigma.generation' "${age[@]}"
  podman --remote=false network prune --force --filter label=io.ainigma.sandbox.managed=v1 "${age[@]}"
}

prune_unused
if (( PODMAN_MIN_FREE_GIB > 0 )); then
  read -r blocks size <<<"$(stat -fc '%a %S' "$HOME")"
  if (( blocks * size < PODMAN_MIN_FREE_GIB * 1024**3 )); then
    echo "Less than $PODMAN_MIN_FREE_GIB GiB free under $HOME. Review retired generations." >&2
    exit 1
  fi
fi
