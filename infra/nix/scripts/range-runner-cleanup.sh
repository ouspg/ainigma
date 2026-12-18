#!/usr/bin/env bash
# Only for the runner's private rootless store, while no trials are active.
set -euo pipefail
unset RANGE_DATABASE_URL RANGE_RUNNER_TOKEN RANGE_PUBLISHABLE_KEY
rm -f "${RUNTIME_DIRECTORY:?}/ready"
filter=label=io.ainigma.runner.managed=v1
podman ps --all --quiet --filter "$filter" | xargs -r podman rm --force --ignore
podman network prune --force --filter "$filter"
# Old release tags otherwise accumulate outside the Nix garbage collector.
podman image prune --all --force --filter label=io.ainigma.runner.image=v1
