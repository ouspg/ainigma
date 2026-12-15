#!/bin/sh
# Materialize self-contained tracks: the builder must never follow shared inputs outside a track.
set -eu
src=$(dirname "$0")
root=${1:?provide a new fixture catalog directory}
mkdir -m 700 -- "$root"
for track in http http-secondary; do
  mkdir "$root/$track"
  cp "$src/$track/challenge.toml" "$src/entrypoint.sh" "$src/Containerfile" "$root/$track/"
done
cp "$src/http-secondary/server.py" "$root/http-secondary/"
