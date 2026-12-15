#!/bin/sh
set -eu
umask 077
out=${AINIGMA_OUTPUT_DIR:?}
mkdir "$out/context"
cp server.py "$out/context/"
cp "${AINIGMA_FLAGS_DIR:?}/flag" "$out/context/answer"
podman build --network=none --layers=false --quiet --timestamp 0 \
  --label "io.ainigma.generation=${AINIGMA_GENERATION_ID:?}" \
  --iidfile "$out/id" -f - "$out/context" <<'CONTAINERFILE'
FROM docker.io/library/python:3.14-alpine@sha256:79f85c2af9a373515e2984df6b14215f22bb6b1015de7b3f007d9563a8cf5b75
COPY --chmod=0444 server.py /fixture.py
COPY --chown=65532:65532 --chmod=0400 answer /private/answer
USER 65532:65532
EXPOSE 8181
ENTRYPOINT ["python", "-IB", "/fixture.py"]
CONTAINERFILE
id=$(cat "$out/id")
printf 'sha256:%s\n' "${id#sha256:}" > "$out/image-id.txt"
