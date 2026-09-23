#!/bin/sh
set -eu
umask 077

: "${AINIGMA_OUTPUT_DIR:?}"
: "${AINIGMA_FLAGS_DIR:?}"
: "${AINIGMA_SEED_FILE:?}"

key=$(cut -c1-32 "$AINIGMA_SEED_FILE")
case "$key" in
  ""|*[!0-9a-f]*) exit 2 ;;
esac
header="$AINIGMA_OUTPUT_DIR/generated_key.hpp"
binary="$AINIGMA_OUTPUT_DIR/malware-builder"
printf '#define MY_SECRET_KEY "%s"\n' "$key" > "$header"
"${CXX:-clang++}" -O1 -fno-inline -fno-lto -include "$header" \
  week4_task1.cpp -o "$binary"

# The published challenge must be an x86_64 Linux ELF, not a host Mach-O.
magic=$(od -An -tx1 -N6 "$binary" | tr -d ' \n')
machine=$(od -An -tx1 -j18 -N2 "$binary" | tr -d ' \n')
case "$magic:$machine" in
  7f454c460201:3e00) ;;
  *) exit 2 ;;
esac

OUTPUT_DIR="$AINIGMA_OUTPUT_DIR" AINIGMA_FLAG="$(cat "$AINIGMA_FLAGS_DIR/answer")" "$binary"
mv "$binary" "$AINIGMA_OUTPUT_DIR/reversable.bin"
