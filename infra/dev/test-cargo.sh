#!/usr/bin/env bash
# Real Cargo regression tests, entirely offline with disposable projects and caches.
set -euo pipefail

: "${AINIGMA_DEV_ROOT:?Run through ./ainigma dev exec bash infra/dev/test-cargo.sh}"
: "${AINIGMA_CARGO:?The pinned Cargo executable is required}"

# Prefer an executable temporary filesystem with room above the cache's
# emergency cleanup threshold.
# Parent directories must not inject Cargo config into this isolated workspace.
scratch=
for base in /dev/shm "${TMPDIR:-/tmp}" /tmp; do
  [[ -d $base && -w $base ]] || continue
  base=$(realpath "$base")
  available=$(df -Pk "$base" | awk 'END {print $4}')
  (( available > 3 * 1024 * 1024 )) || continue
  ancestor=$base
  while [[ ! -e $ancestor/.cargo/config && ! -e $ancestor/.cargo/config.toml && $ancestor != / ]]; do
    ancestor=$(dirname "$ancestor")
  done
  [[ ! -e $ancestor/.cargo/config && ! -e $ancestor/.cargo/config.toml ]] || continue
  candidate=$(mktemp -d "$base/ainigma-cargo-test.XXXXXX") || continue
  printf '#!/bin/sh\nexit 0\n' > "$candidate/probe"
  chmod +x "$candidate/probe"
  if "$candidate/probe" 2>/dev/null; then
    scratch=$candidate
    break
  fi
  rm -rf -- "$candidate"
done
[[ -n $scratch ]] || { echo 'Need an executable temporary filesystem with over 3 GiB free for Cargo tests.' >&2; exit 1; }
trap 'rm -rf -- "$scratch"' EXIT

export HOME="$scratch/home" TMPDIR="$scratch/tmp"
export XDG_CACHE_HOME="$HOME/.cache" XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
mkdir -p "$HOME" "$TMPDIR"
unset AINIGMA_RUST_CACHE CARGO_HOME CARGO_TARGET_DIR CARGO_BUILD_TARGET_DIR CARGO_BUILD_BUILD_DIR \
  CARGO_BUILD_TARGET RUSTFLAGS CARGO_ENCODED_RUSTFLAGS \
  RUSTC_WRAPPER RUSTC_WORKSPACE_WRAPPER CARGO_BUILD_RUSTC_WRAPPER CARGO_BUILD_RUSTC_WORKSPACE_WRAPPER CLIPPY_CONF_DIR
export CARGO_BUILD_JOBS=1 CARGO_NET_OFFLINE=true

# The sibling workspaces have identical package identities and source mtimes.
# The library belongs to each workspace, while the path dependency is shared.
a="$scratch/checkout A"
b="$scratch/checkout B"
mkdir -p "$scratch/shared/src"
cat > "$scratch/shared/Cargo.toml" <<'TOML'
[package]
name = "cache-shared"
version = "0.1.0"
edition = "2024"
TOML
cat > "$scratch/shared/src/lib.rs" <<'RS'
pub fn prefix() -> &'static str {
    "shared"
}
RS
for project in "$a" "$b"; do
  mkdir -p "$project/src" "$project/local/src"
  cat > "$project/Cargo.toml" <<'TOML'
[workspace]
members = ["local"]
resolver = "3"

[package]
name = "cache-demo"
version = "0.1.0"
edition = "2024"

[dependencies]
cache-local = { path = "local" }
cache-shared = { path = "../shared" }

[features]
special = ["cache-local/special"]
TOML
  cat > "$project/local/Cargo.toml" <<'TOML'
[package]
name = "cache-local"
version = "0.1.0"
edition = "2024"

[features]
special = []
TOML
  cat > "$project/src/main.rs" <<'RS'
fn output() -> String {
    format!(
        "{}:{}:{}",
        cache_shared::prefix(),
        cache_local::branch(),
        cache_local::mode()
    )
}

fn main() {
    println!("{}", output());
}

#[test]
fn expected_checkout() {
    assert_eq!(output(), std::env::var("EXPECTED_OUTPUT").unwrap());
}
RS
  branch=${project##* }
  cat > "$project/local/src/lib.rs" <<RS
pub fn branch() -> &'static str {
    "$branch"
}

pub fn mode() -> &'static str {
    if cfg!(feature = "special") {
        "on"
    } else {
        "off"
    }
}
RS
  # B compiles normally, but Clippy must inspect its own source after A.
  if [[ $project == "$b" ]]; then
    sed -e '/"B"/i\
    let _ = 1 == 1;' "$project/local/src/lib.rs" > "$project/local/src/lib.rs.new"
    mv "$project/local/src/lib.rs.new" "$project/local/src/lib.rs"
  fi
done
find "$a" "$b" "$scratch/shared" -type f -exec touch -t 200001010000 {} +

output="$scratch/stdout"
errors="$scratch/stderr"
fail() {
  echo "Cargo test failed: $*" >&2
  cat "$errors" "$output" >&2
  exit 1
}
run_cargo() (
  local project=$1
  shift
  cd "$project"
  timeout 60 cargo "$@" > "$output" 2> "$errors"
)
command_cargo() {
  run_cargo "$@" || fail "cargo ${*:2} in $1"
}
# `cargo test` also writes human-readable harness output to stdout.
artifact() {
  jq -Ren --arg crate "$1" '[inputs | fromjson? | select(.reason == "compiler-artifact" and .target.name == $crate)] | if length == 1 then .[0] else error("expected one artifact for " + $crate) end' "$output"
}
freshness() {
  local crate=$1 expected=$2 actual
  actual=$(artifact "$crate" | jq -r '.fresh') || fail "missing $crate artifact"
  [[ $actual == "$expected" ]] || fail "expected $crate fresh=$expected, got $actual"
}
build() {
  local project=$1 expected=$2 shared_fresh=$3 workspace_fresh=$4 binary
  shift 4
  command_cargo "$project" build --offline --message-format=json "$@"
  binary=$(artifact cache-demo | jq -er '.executable') || fail 'missing executable'
  [[ $binary == "$HOME/"* ]] || fail "executable outside the disposable home: $binary"
  [[ $(timeout 10 "$binary") == "shared:$expected" ]] || fail "wrong binary contents for $expected"
  freshness cache_shared "$shared_fresh"
  freshness cache_local "$workspace_fresh"
  freshness cache-demo "$workspace_fresh"
}

build "$a" A:off false false
build "$b" B:off true false
build "$a" A:off true true

# Resolve explicit manifests from inside another checkout and at its member.
build "$a/local" A:off true true -p cache-demo
build "$a/local" B:off true true --manifest-path "$b/Cargo.toml"
build "$scratch" A:off true true --manifest-path="$a/Cargo.toml"

command_cargo "$a" check --offline --workspace --message-format=json
command_cargo "$b" check --offline --workspace --message-format=json
freshness cache_shared true
command_cargo "$a" check --offline --workspace --message-format=json
freshness cache_local true
freshness cache-demo true

EXPECTED_OUTPUT=shared:A:off command_cargo "$a" test --offline --message-format=json
EXPECTED_OUTPUT=shared:B:off command_cargo "$b" test --offline --message-format=json
freshness cache_shared true
EXPECTED_OUTPUT=shared:A:off command_cargo "$a" test --offline --message-format=json
freshness cache-demo true

build "$a" A:on true false --features special
build "$b" B:on true false --features special
build "$a" A:on true true --features special
build "$b" B:off true true

build "$a" A:off false false --release
build "$b" B:off true false --release
build "$a" A:off true true --release
build "$a" A:off true true

# An explicit target and compiler flags each change the compilation units.
# Returning to the original host build should still be fully warm.
host=$(rustc --print host-tuple)
build "$a" A:off false false --target "$host"
build "$b" B:off true false --target "$host"
build "$a" A:off true true --target "$host"
RUSTFLAGS=-Copt-level=1 build "$a" A:off false false
RUSTFLAGS=-Copt-level=1 build "$b" B:off true false
RUSTFLAGS=-Copt-level=1 build "$a" A:off true true
build "$a" A:off true true

command_cargo "$a" fmt --all -- --check
command_cargo "$b" fmt --all -- --check
command_cargo "$a" clippy --offline --workspace --message-format=json -- -D warnings
if run_cargo "$b" clippy --offline --workspace --message-format=json -- -D warnings; then
  fail 'Clippy incorrectly accepted checkout B'
fi
jq -Ren 'any(inputs | fromjson?; .reason == "compiler-message" and .message.code.code == "clippy::eq_op")' "$output" > /dev/null || fail 'Clippy did not report the expected lint'
command_cargo "$a" clippy --offline --workspace --message-format=json -- -D warnings

# A source edit must invalidate the affected library and its consumer, while B
# and the common dependency remain valid.
sed -e 's/"A"/"A2"/' "$a/local/src/lib.rs" > "$a/local/src/lib.rs.new"
mv "$a/local/src/lib.rs.new" "$a/local/src/lib.rs"
build "$a" A2:off true false
build "$b" B:off true true
build "$a" A2:off true true

# The host can launch workers from another checkout. Capture the handoff
# after an offline fetch without touching Podman, Supabase or live locks.
(
  cd "$b"
  mkdir -p infra "$scratch/bin"
  ln -s "$AINIGMA_DEV_ROOT/infra/dev" infra/dev
  cat >"$scratch/bin/podman-compose" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ $AINIGMA_DEV_WORKDIR == "$PWD" ]]
[[ $AINIGMA_DEV_WORKSPACE == "$(printf %s "$PWD" | sha256sum | cut -c1-24)" ]]
[[ $(readlink "$CARGO_HOME/wrappers/$AINIGMA_DEV_WORKSPACE/env") == /usr/bin/env ]]
STUB
  chmod +x "$scratch/bin/podman-compose"
  unset AINIGMA_DEV_SUPABASE_DIR
  export PATH="$scratch/bin:$PATH" XDG_RUNTIME_DIR="$scratch" AINIGMA_DEV_WORKSPACE=stale
  export CARGO_HOME="$HOME/.cache/ainigma/rust/cargo" AINIGMA_RUST_COMPOSE=unused
  timeout 60 bash infra/dev/workers.sh teaching run
)

[[ ! -e $a/target && ! -e $b/target && ! -e $scratch/shared/target ]] || fail 'build artifacts in a source checkout'
echo 'Cargo cache regression tests passed.'
