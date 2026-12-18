#!/usr/bin/env bash
# Exercise the CLI in a disposable checkout with no real dev tools or services.
set -euo pipefail

source_root=$(realpath "$(dirname "$0")/../..")
scratch=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/dev checkout"
fixture_home="$scratch/dev home"
caller="$scratch/caller"
bin="$scratch/bin"
trace="$scratch/trace"
output="$scratch/output"

mkdir -p "$checkout/infra/dev/bin" "$checkout/node_modules/.bin" "$fixture_home" "$caller" "$bin"
cp -P "$source_root/ainigma" "$checkout/ainigma"
cp "$source_root/infra/dev/bin/ainigma" "$checkout/infra/dev/bin/ainigma"
cat >"$checkout/infra/dev/podman.sh" <<'STUB'
exec private-podman "$@"
STUB

# Restrict PATH to the shell utilities and fakes, so a regression cannot start a real service.
for utility in bash dirname realpath cat sha256sum cut mkdir ln flock uname; do
  ln -s "$(command -v "$utility")" "$bin/$utility"
done

cat >"$bin/dispatch" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
tool=${0##*/}
if [[ $tool == nix && $1 == develop ]]; then
  [[ $# -ge 5 && $1 == develop && $3 == --no-write-lock-file && $4 == -c ]]
  if [[ $(uname -s) == Linux ]]; then
    [[ $2 == .#range ]]
  else
    [[ $2 == . ]]
  fi
  shift 4
  export AINIGMA_CARGO_POLICY="$CLI_TEST_CHECKOUT/infra/dev/cargo-cache.py"
  export CARGO_TARGET_DIR="$HOME/.cache/ainigma/rust/target"
  exec "$@"
fi
if [[ $tool == ainigma ]]; then
  [[ -z ${AINIGMA_CARGO_POLICY:-} ]]
else
  [[ ${AINIGMA_CARGO_POLICY:-} == "$CLI_TEST_CHECKOUT/infra/dev/cargo-cache.py" ]]
fi
if [[ $tool == cargo ]]; then [[ ${SQLX_OFFLINE:-} == true ]]; fi
printf '%q ' "$PWD" "$tool" "$@" >> "$CLI_TEST_TRACE"
printf '\n' >> "$CLI_TEST_TRACE"
exit "$CLI_TEST_TOOL_STATUS"
STUB
chmod +x "$bin/dispatch"
for tool in nix cargo vp npm sample-tool private-podman; do
  ln -s dispatch "$bin/$tool"
done
ln -s "$bin/dispatch" "$checkout/node_modules/.bin/ainigma"
ln -s "$bin/dispatch" "$checkout/node_modules/.bin/vp"

fail() {
  echo "CLI test failed: $*" >&2
  cat "$output" >&2
  exit 1
}

invoke() {
  local expected_status=$1 status=0
  shift
  : >"$trace"
  (
    cd "$caller"
    env -i HOME="$fixture_home" PATH="$bin" CLI_TEST_CHECKOUT="$checkout" \
      CLI_TEST_TRACE="$trace" CLI_TEST_TOOL_STATUS="${tool_status:-0}" "$checkout/ainigma" "$@"
  ) >"$output" 2>&1 || status=$?
  [[ $status == "$expected_status" ]] || fail "expected exit $expected_status, got $status from $*"
}

assert_command() {
  local expected
  printf -v expected '%q ' "$@"
  [[ $(<"$trace") == "$expected" ]] || fail "expected dispatch [$expected], got [$(<"$trace")]"
}

assert_no_dispatch() {
  [[ ! -s $trace ]] || fail "unexpected dispatch [$(<"$trace")]"
}

invoke 0 dev help
grep -qF 'dev exec' "$output" || fail "help is missing the exec command"
assert_no_dispatch

invoke 0 dev install
assert_command "$checkout" vp install --frozen-lockfile

# A global vp must not take over bootstrapping a new checkout.
rm "$checkout/node_modules/.bin/vp"
invoke 0 dev install
assert_command "$checkout" npm ci
ln -s "$bin/dispatch" "$checkout/node_modules/.bin/vp"

invoke 0 dev build rust ainigma-range-api
assert_command "$checkout" cargo build --locked -p ainigma-range-api

invoke 0 dev check rust
assert_command "$checkout" cargo check --locked --workspace --features ainigma-sandbox-worker/dev-podman

tool_status=42 invoke 42 dev check rust
assert_command "$checkout" cargo check --locked --workspace --features ainigma-sandbox-worker/dev-podman

invoke 0 dev test rust ainigma-range-api
assert_command "$checkout" cargo test --locked -p ainigma-range-api

invoke 0 dev lint rust ainigma-range-api
printf -v fmt '%q ' "$checkout" cargo fmt -p ainigma-range-api -- --check
printf -v clippy '%q ' "$checkout" cargo clippy --locked -p ainigma-range-api --all-targets -- -D warnings
[[ $(<"$trace") == "$fmt"$'\n'"$clippy" ]] || fail "expected formatting then Clippy"

tool_status=42 invoke 42 dev lint rust ainigma-range-api
assert_command "$checkout" cargo fmt -p ainigma-range-api -- --check

invoke 0 dev test rust ainigma-sandbox-worker 'tests::example'
assert_command "$checkout" cargo test --locked -p ainigma-sandbox-worker --features dev-podman 'tests::example'

invoke 0 dev build nix range-api checks.x86_64-linux.fmt
assert_command "$checkout" nix build --no-link --print-build-logs .#range-api .#checks.x86_64-linux.fmt

invoke 0 dev check js apps/range-web 'path with spaces.ts'
assert_command "$checkout" vp check apps/range-web 'path with spaces.ts'

invoke 0 dev test js apps/range-web
assert_command "$checkout" vp test apps/range-web

invoke 0 dev run range:test:vault -- 'two words'
assert_command "$checkout" vp run range:test:vault -- 'two words'

if [[ $(uname -s) == Linux ]]; then
  for suite in db range-db; do
    invoke 0 dev test "$suite"
    assert_command "$checkout" private-podman bash infra/dev/test-supabase.sh "$suite"
  done
  for script in supabase:types:public supabase:reset_db:tasks range:supabase:test:plpgsql; do
    invoke 0 dev run "$script"
    assert_command "$checkout" private-podman vp run "$script"
  done
  invoke 0 dev exec supabase --workdir cyber-range status
  assert_command "$checkout" private-podman supabase --workdir cyber-range status
  invoke 0 dev exec -C infra/dev supabase status
  assert_command "$checkout/infra/dev" private-podman supabase status
  invoke 0 dev test auth
  assert_command "$checkout" private-podman "$checkout/ainigma" dev run test:auth
fi

invoke 0 dev exec sample-tool --literal 'two words' ''
assert_command "$checkout" sample-tool --literal 'two words' ''

invoke 0 dev exec -C infra/dev sample-tool --literal 'two words'
assert_command "$checkout/infra/dev" sample-tool --literal 'two words'

tool_status=42 invoke 42 dev exec sample-tool
assert_command "$checkout" sample-tool

invoke 0 publish --name 'my challenge'
assert_command "$caller" ainigma publish --name 'my challenge'

invoke 2 dev unknown-command
assert_no_dispatch
invoke 2 dev build unknown-target
assert_no_dispatch
invoke 2 dev install unexpected
assert_no_dispatch
invoke 2 dev check rust ainigma-range-api unexpected
assert_no_dispatch
invoke 2 dev test rust ainigma-range-api --target-dir
assert_no_dispatch
invoke 2 dev fmt js
assert_no_dispatch
invoke 2 dev test range-db extra
assert_no_dispatch
invoke 2 dev run
assert_no_dispatch
invoke 2 dev exec
assert_no_dispatch

key=$(printf %s "$checkout" | sha256sum | cut -c1-16)
web_cache="$fixture_home/.cache/ainigma/web"
invoke 0 dev build range-web
assert_command "$checkout" vp -C apps/range-web run build --outDir "$web_cache/$key/range-web/dist"
[[ -L $web_cache/$key/node_modules ]] || fail "missing build dependency symlink"
[[ $(realpath "$web_cache/$key/node_modules") == "$checkout/node_modules" ]] || fail "wrong build dependency symlink"
invoke 0 dev run build:web
assert_command "$checkout" vp -C apps/web run build --outDir "$web_cache/$key/teaching/dist"
[[ $(readlink "$web_cache/$key/teaching/node_modules") == "$checkout/apps/web/node_modules" ]] || fail "wrong site dependency symlink"

# A redirected cache must not create build artifacts inside the checkout.
mv "$web_cache" "$web_cache.old"
mkdir "$checkout/redirected-cache"
ln -s "$checkout/redirected-cache" "$web_cache"
invoke 1 dev build range-web
assert_no_dispatch
[[ ! -e $checkout/redirected-cache/$key ]] || fail "wrote to a redirected cache"

echo 'Development CLI tests passed.'
