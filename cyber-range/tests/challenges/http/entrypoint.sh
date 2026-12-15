#!/bin/sh
# Invoked only by the artifact builder in the trusted task directory.
set -eu
umask 077
out=${AINIGMA_OUTPUT_DIR:?}
flags=${AINIGMA_FLAGS_DIR:?}
case ${AINIGMA_PARAM_VARIANT:-} in
  first|second) printf 'CMD ["%s"]\n' "$AINIGMA_PARAM_VARIANT" > "$out/command" ;;
  "") : > "$out/command" ;;
  *) exit 1 ;;
esac
# Cache only the application. The last build sees a private input directory.
podman build --layers --network=none --timestamp 0 --quiet --iidfile "$out/base" -f - . <<'BASE'
FROM docker.io/library/python:3.14-alpine@sha256:79f85c2af9a373515e2984df6b14215f22bb6b1015de7b3f007d9563a8cf5b75

COPY --chmod=0444 server.py /fixture.py
COPY --chmod=0444 app.html app.js /
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["python", "-IB", "/fixture.py"]
BASE
mkdir "$out/private"
printf "%s\n" "${AINIGMA_GENERATION_ID:?}" > "$out/private/ainigma-generation"
if test -f "$flags/flag"; then
  cp "$flags/flag" "$out/private/ainigma-flag"
else
  jq -cn --rawfile first "$flags/first" --rawfile second "$flags/second" \
    '{first:$first,second:$second}' > "$out/private/ainigma-flags.json"
fi
{
  base=$(cat "$out/base")
  printf 'FROM sha256:%s\n' "${base#sha256:}"
  cat "$out/command"
  printf '%s\n' 'COPY --chown=65532:65532 --chmod=0400 ainigma-* /private/'
} > "$out/Containerfile"
podman build --network=none --layers=false --pull=never --quiet --timestamp 0 \
  --label "io.ainigma.generation=${AINIGMA_GENERATION_ID:?}" \
  --iidfile "$out/id" -f "$out/Containerfile" "$out/private"
id=$(cat "$out/id")
printf 'sha256:%s\n' "${id#sha256:}" > "$out/image-id.txt"
