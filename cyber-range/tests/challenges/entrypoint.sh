#!/bin/sh
set -eu
umask 077
out=${AINIGMA_OUTPUT_DIR:?}
flags=${AINIGMA_FLAGS_DIR:?}
context=$out/context
site=$context/payload/site
mkdir -p "$site" "$context/site"
cp Containerfile "$context/"
# Keep the generation marker in the private layer but outside the HTTP document root.
printf '%s\n' "${AINIGMA_GENERATION_ID:?}" > "$context/payload/generation"
target=primary
case ${AINIGMA_PARAM_FORMAT:-json} in
  json) jq -cn --rawfile answer "$flags/flag" '{answer:$answer}' > "$site/receipt.json" ;;
  stages) jq -cn --rawfile first "$flags/first" --rawfile second "$flags/second" \
    '{first:$first,second:$second}' > "$site/receipt.json" ;;
  text)
    target=secondary
    cp server.py "$context/"
    cp "$flags/flag" "$site/receipt.txt" ;;
  *) exit 1 ;;
esac
printf '%s\n' "${AINIGMA_PARAM_VARIANT:-default}" > "$context/site/variant.txt"
printf '{"ready":true}\n' > "$context/site/ready"
podman build --network=none --layers --quiet --timestamp 0 --target "$target" \
  --label "io.ainigma.generation=$AINIGMA_GENERATION_ID" \
  --iidfile "$out/id" "$context"
id=$(cat "$out/id")
printf 'sha256:%s\n' "${id#sha256:}" > "$out/image-id.txt"
