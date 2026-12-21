#!/usr/bin/env bash
# Only for the runner's private rootless store, while no trials are active.
set -euo pipefail

keep=()
ensure_image() {
  local tag=$1 manifest=$2 archive=$3 id current
  # dockerTools names the config by its SHA-256, which is Podman's image ID.
  id=$(jq -er --arg tag "$tag" '
    select(length == 1 and .[0].RepoTags == [$tag])
    | .[0].Config | capture("^(?<id>[0-9a-f]{64})[.]json$").id
  ' "$manifest")
  current=$(podman images --quiet --no-trunc "$tag")
  if [[ $current != "sha256:$id" ]]; then
    podman load --quiet --input "$archive"
    if [[ $(podman image inspect --format '{{.Id}}' "$tag") != "$id" ]]; then
      echo "Loaded image does not match the release manifest for $tag" >&2
      exit 1
    fi
  fi
  keep+=(--filter "id!=$id")
}

ensure_image "$1" "$2" "$3"
ensure_image "$4" "$5" "$6"
# Only retire unused runner images once both release images are available.
podman image prune --all --force --filter label=io.ainigma.runner.image=v1 "${keep[@]}"
