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
refresh_trace="$scratch/refresh-trace"
requisites_trace="$scratch/requisites-trace"
repair_marker="$scratch/repair-marker"
verification_profile="$scratch/verification-profile"
output="$scratch/output"

mkdir -p "$checkout/infra/dev/bin" "$checkout/node_modules/.bin" "$fixture_home" "$caller" "$bin"
cp -P "$source_root/ainigma" "$checkout/ainigma"
cp "$source_root/infra/dev/bin/ainigma" "$checkout/infra/dev/bin/ainigma"
cp "$source_root"/infra/dev/{operations.sh,justfile} "$checkout/infra/dev/"
ln -s "$(command -v just)" "$bin/just"
cat >"$checkout/infra/dev/podman.sh" <<'STUB'
exec private-podman "$@"
STUB

# Restrict PATH to the shell utilities and fakes, so a regression cannot start a real service.
for utility in bash dirname realpath cat sha256sum cut mkdir ln flock uname timeout mktemp rm; do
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
  # Prevent an infinitely recursive launcher from stalling the suite.
  if [[ -s $CLI_TEST_REFRESH_TRACE ]]; then
    echo "Unexpected second Nix environment refresh" >&2
    exit 99
  fi
  printf 'develop\n' >> "$CLI_TEST_REFRESH_TRACE"
  shift 4
  export AINIGMA_DEV_ROOT="$CLI_TEST_CHECKOUT"
  export AINIGMA_JUST="$CLI_TEST_REFRESH_JUST"
  export AINIGMA_CARGO="$CLI_TEST_REFRESH_CARGO"
  export CARGO_TARGET_DIR="$HOME/.cache/ainigma/rust/target"
  exec "$@"
fi
if [[ $tool == nix-store ]]; then
  [[ $1 == --query && $2 == --requisites && -e $3 ]]
  printf '%q ' "$PWD" "$tool" "$@" >> "$CLI_TEST_REQUISITES_TRACE"
  printf '\n' >> "$CLI_TEST_REQUISITES_TRACE"
  if [[ -e $CLI_TEST_REPAIR_MARKER ]]; then
    printf '%s\n' "$CLI_TEST_REFRESH_JUST"
  else
    printf '%s\n' "$CLI_TEST_REQUISITES"
  fi
  exit 0
fi
if [[ $tool == nix && $1 == build && $2 == --no-link && ${3:-} == --repair ]]; then
  [[ $# -ge 4 ]]
  case $CLI_TEST_REPAIR_OUTCOME in
    success) : > "$CLI_TEST_REPAIR_MARKER" ;;
    missing) ;;
    refused)
      echo 'error: daemon refused store repair' >&2
      CLI_TEST_TOOL_STATUS=17 ;;
  esac
fi
if [[ $tool == nix && $1 == print-dev-env ]]; then
  [[ $# == 5 && $2 == --no-write-lock-file && $3 == --profile ]]
  ln -s "$CLI_TEST_REFRESH_JUST" "$4"
  printf '%s\n' "$4" > "$CLI_TEST_VERIFICATION_PROFILE"
fi
if [[ $tool == nix && $1 == store && $2 == verify ]]; then
  [[ $# == 4 && $3 == --recursive && $4 == "$(<"$CLI_TEST_VERIFICATION_PROFILE")" && -e $4 ]]
  CLI_TEST_TOOL_STATUS=$CLI_TEST_VERIFY_STATUS
fi
if [[ $tool == ainigma ]]; then
  [[ -z ${AINIGMA_DEV_ROOT:-} ]]
elif [[ $tool != nix || ( $1 != print-dev-env && $1 != store && ${3:-} != --repair ) ]]; then
  [[ ${AINIGMA_DEV_ROOT:-} == "$CLI_TEST_CHECKOUT" ]]
fi
if [[ $tool == cargo ]]; then [[ ${SQLX_OFFLINE:-} == true ]]; fi
printf '%q ' "$PWD" "$tool" "$@" >> "$CLI_TEST_TRACE"
printf '\n' >> "$CLI_TEST_TRACE"
exit "$CLI_TEST_TOOL_STATUS"
STUB
chmod +x "$bin/dispatch"
for tool in nix nix-store cargo vp npm sample-tool private-podman journalctl; do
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
  : >"$refresh_trace"
  : >"$requisites_trace"
  rm -f "$repair_marker"
  : >"$verification_profile"
  (
    cd "$caller"
    env -i HOME="$fixture_home" PATH="$bin" CLI_TEST_CHECKOUT="$checkout" \
      JUST_DRY_RUN=true JUST_NO_DEPS=true \
      AINIGMA_DEV_ROOT="${dev_root:-}" AINIGMA_JUST="${cached_just:-}" AINIGMA_CARGO="${cached_cargo:-}" \
      CLI_TEST_REFRESH_JUST="${refresh_just:-$bin/just}" CLI_TEST_REFRESH_CARGO="${refresh_cargo:-$bin/cargo}" \
      CLI_TEST_REFRESH_TRACE="$refresh_trace" CLI_TEST_VERIFICATION_PROFILE="$verification_profile" \
      CLI_TEST_REQUISITES_TRACE="$requisites_trace" CLI_TEST_REPAIR_MARKER="$repair_marker" \
      CLI_TEST_REQUISITES="${requisites:-$checkout/dependency}" CLI_TEST_REPAIR_OUTCOME="${repair_outcome:-success}" \
      CLI_TEST_VERIFY_STATUS="${verify_status:-0}" \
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

for help_arg in help --help -h; do
  invoke 0 dev "$help_arg"
  grep -qF 'dev exec' "$output" || fail "help is missing the exec command"
  grep -qF 'dev repair nix' "$output" || fail "help is missing the repair command"
  assert_no_dispatch
done
invoke 0 dev
grep -qF 'dev exec' "$output" || fail "default help is missing the exec command"
assert_no_dispatch

# Healthy pinned tools can be reused without entering Nix again.
dev_root="$checkout" cached_just="$bin/just" cached_cargo="$bin/cargo" invoke 0 dev check rust
assert_command "$checkout" cargo check --locked --workspace --features ainigma-sandbox-worker/dev-podman
[[ ! -s $refresh_trace ]] || fail "refreshed a healthy cached environment"

# Unusable pinned paths must trigger refresh even when PATH still
# contains executables with the same names.
ln -s "$scratch/missing" "$scratch/dangling"
mkdir "$scratch/directory"
: >"$scratch/not-executable"
for invalid_pin in "$scratch/missing" "$scratch/dangling" "$scratch/directory" "$scratch/not-executable"; do
  dev_root="$checkout" cached_just="$invalid_pin" cached_cargo="$bin/cargo" invoke 0 dev check rust
  assert_command "$checkout" cargo check --locked --workspace --features ainigma-sandbox-worker/dev-podman
  [[ $(<"$refresh_trace") == develop ]] || fail "did not refresh invalid Just pin"

  dev_root="$checkout" cached_just="$bin/just" cached_cargo="$invalid_pin" invoke 0 dev check rust
  assert_command "$checkout" cargo check --locked --workspace --features ainigma-sandbox-worker/dev-podman
  [[ $(<"$refresh_trace") == develop ]] || fail "did not refresh invalid Cargo pin"

  dev_root="$checkout" cached_just="$invalid_pin" cached_cargo="$bin/cargo" \
    refresh_just="$invalid_pin" invoke 1 dev check rust
  [[ $(<"$refresh_trace") == develop ]] || fail "did not refresh invalid Just pin"
  grep -qF -- "$invalid_pin" "$output" || fail "missing diagnostic for invalid Just pin"
  assert_no_dispatch

  dev_root="$checkout" cached_just="$bin/just" cached_cargo="$invalid_pin" \
    refresh_cargo="$invalid_pin" invoke 1 dev check rust
  [[ $(<"$refresh_trace") == develop ]] || fail "did not refresh invalid Cargo pin"
  grep -qF -- "$invalid_pin" "$output" || fail "missing diagnostic for invalid Cargo pin"
  assert_no_dispatch
done

# Local Nix integrity checking stops before verification for dangling GC roots.
mkdir -p "$checkout/.direnv/flake-inputs"
for link in "$checkout/.direnv/flake-profile-range" "$checkout/.direnv/flake-inputs/nixpkgs"; do
  ln -s "$scratch/missing" "$link"
  invoke 1 dev check nix
  grep -qF -- "${link#"$checkout"/}" "$output" || fail "missing diagnostic for dangling Nix link"
  assert_no_dispatch
  rm "$link"
done

# A valid profile can still refer to objects the store has lost.
ln -s "$bin/just" "$checkout/.direnv/flake-profile-range"
dev_root="$checkout" cached_just="$bin/just" cached_cargo="$bin/cargo" invoke 1 dev check nix
grep -qF "$checkout/dependency" "$output" || fail "missing dependency was not reported"
assert_no_dispatch
rm "$checkout/.direnv/flake-profile-range"

# A checkout without cached Nix links still verifies the selected dev shell.
dev_root="$checkout" cached_just="$bin/just" cached_cargo="$bin/cargo" invoke 0 dev check nix
profile=$(<"$verification_profile")
[[ -n $profile ]] || fail "did not create a verification profile"
[[ ! -e ${profile%/*} ]] || fail "temporary profile was not cleaned up"
shell=.
if [[ $(uname -s) == Linux ]]; then shell=.#range; fi
printf -v print_env '%q ' "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"
printf -v verify '%q ' "$checkout" nix store verify --recursive "$profile"
[[ $(<"$trace") == "$print_env"$'\n'"$verify" ]] || fail "expected dev shell profile verification"

# Even if Just is missing, diagnosis must work without attempting a shell refresh.
dev_root="$checkout" cached_just="$scratch/dangling" cached_cargo="$bin/cargo" verify_status=2 invoke 2 dev check nix
[[ ! -s $refresh_trace && -s $verification_profile ]] || fail "diagnostics require a working shell"
profile=$(<"$verification_profile")
[[ ! -e ${profile%/*} ]] || fail "failed verification leaked its profile"

tool_status=42 invoke 42 dev check nix
profile=$(<"$verification_profile")
assert_command "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"

# Store repair rejects unexpected paths before asking Nix to modify the store.
missing_path=/nix/store/00000000000000000000000000000000-fixture
second_missing_path=/nix/store/11111111111111111111111111111111-fixture
missing_requisites="$missing_path"$'\n'"$second_missing_path"
for link in "$checkout/.direnv/flake-profile-range" "$checkout/.direnv/flake-inputs/nixpkgs"; do
  ln -s "$scratch/missing" "$link"
  invoke 1 dev repair nix
  grep -qF -- "${link#"$checkout"/}" "$output" || fail "missing repair diagnostic for invalid Nix link"
  assert_no_dispatch
  rm "$link"
done
ln -s "$bin/just" "$checkout/.direnv/flake-profile-range"
for invalid_path in "$checkout/dependency" "$missing_path/subpath" "$missing_path.drv"; do
  requisites="$missing_path"$'\n'"$invalid_path" invoke 1 dev repair nix
  grep -qF "$invalid_path" "$output" || fail "missing diagnostic for invalid repair candidate"
  assert_no_dispatch
done

# Healthy profiles only need verification. Repair must run even without cached tools.
requisites="$bin/just" dev_root="$checkout" cached_just="$scratch/dangling" invoke 0 dev repair nix
profile=$(<"$verification_profile")
printf -v print_env '%q ' "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"
printf -v verify '%q ' "$checkout" nix store verify --recursive "$profile"
[[ $(<"$trace") == "$print_env"$'\n'"$verify" ]] || fail "healthy Nix store attempted repair"
[[ ! -s $refresh_trace && ! -e ${profile%/*} ]] || fail "repair required a working shell or leaked its temporary profile"

# A successful repair must recheck the cached roots, realize the shell, and verify its closure.
requisites="$missing_requisites" invoke 0 dev repair nix
profile=$(<"$verification_profile")
printf -v repair '%q ' "$checkout" nix build --no-link --repair "$missing_path" "$second_missing_path"
printf -v print_env '%q ' "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"
printf -v verify '%q ' "$checkout" nix store verify --recursive "$profile"
[[ $(<"$trace") == "$repair"$'\n'"$print_env"$'\n'"$verify" ]] || fail "expected repair followed by dev shell verification"
printf -v query '%q ' "$checkout" nix-store --query --requisites .direnv/flake-profile-range
printf -v new_query '%q ' "$checkout" nix-store --query --requisites "$profile"
[[ $(<"$requisites_trace") == "$query"$'\n'"$query"$'\n'"$new_query" ]] || fail "repair did not check cached and current roots"
[[ ! -s $refresh_trace && ! -e ${profile%/*} ]] || fail "repair leaked its temporary profile or refreshed the shell"

requisites="$missing_requisites" repair_outcome=refused invoke 17 dev repair nix
grep -qF 'daemon refused store repair' "$output" || fail "missing daemon repair error"
assert_command "$checkout" nix build --no-link --repair "$missing_path" "$second_missing_path"
[[ $(<"$requisites_trace") == "$query" ]] || fail "queried repaired paths after daemon refusal"

requisites="$missing_requisites" repair_outcome=missing invoke 1 dev repair nix
grep -qF "$missing_path" "$output" || fail "missing diagnostic for path still absent after repair"
grep -qF 'store administrator' "$output" || fail "unsuccessful repair should explain how to recover"
profile=$(<"$verification_profile")
printf -v print_env '%q ' "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"
[[ $(<"$trace") == "$repair"$'\n'"$print_env" ]] || fail "verified dev shell despite missing dependencies"
[[ $(<"$requisites_trace") == "$query"$'\n'"$query" ]] || fail "did not detect paths still absent after repair"
[[ ! -e ${profile%/*} ]] || fail "failed repair leaked its temporary profile"
rm "$checkout/.direnv/flake-profile-range"

# A missing dynamic loader can break an executable Just, and a fresh checkout
# can have missing dependencies without any direnv profile.
printf '#!/does/not/exist\n' >"$scratch/broken-just"
chmod +x "$scratch/broken-just"
dev_root="$checkout" cached_just="$scratch/broken-just" cached_cargo="$bin/cargo" \
  requisites="$missing_requisites" invoke 0 dev repair nix
profile=$(<"$verification_profile")
printf -v print_env '%q ' "$checkout" nix print-dev-env --no-write-lock-file --profile "$profile" "$shell"
printf -v verify '%q ' "$checkout" nix store verify --recursive "$profile"
[[ $(<"$trace") == "$print_env"$'\n'"$repair"$'\n'"$verify" ]] || fail "did not repair fresh shell without Just"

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

invoke 0 dev test rust ainigma-range-api 'test with "quotes"'
assert_command "$checkout" cargo test --locked -p ainigma-range-api 'test with "quotes"'

invoke 0 dev build nix range-api checks.x86_64-linux.fmt
assert_command "$checkout" nix build --no-link --print-build-logs .#range-api .#checks.x86_64-linux.fmt

invoke 0 dev check js apps/range-web 'path with spaces.ts' 'path with "quotes".ts' --flag ''
assert_command "$checkout" vp check apps/range-web 'path with spaces.ts' 'path with "quotes".ts' --flag ''
tool_status=42 invoke 42 dev check js apps/range-web
assert_command "$checkout" vp check apps/range-web

invoke 0 dev test js apps/range-web
assert_command "$checkout" vp test apps/range-web

invoke 0 dev test e2e
assert_command "$checkout" vp run range:e2e

# Test the aggregate graph and order, including inherited Just settings.
invoke 0 dev test range
printf -v web '%q ' "$checkout" vp -C apps/range-web run test
printf -v runner '%q ' "$checkout" vp run --filter @ainigma/range-evaluation-runner test
printf -v client '%q ' "$checkout" vp -C cyber-range/client test
[[ $(<"$trace") == "$web"$'\n'"$runner"$'\n'"$client" ]] || fail "expected web, runner and client tests"

tool_status=42 invoke 42 dev test range
assert_command "$checkout" vp -C apps/range-web run test

invoke 0 dev run range:test:vault -- 'two words' "single 'quotes'" "\$literal" --flag=value ''
assert_command "$checkout" vp run range:test:vault -- 'two words' "single 'quotes'" "\$literal" --flag=value ''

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
invoke 2 dev --list
assert_no_dispatch
invoke 2 dev build unknown-target
assert_no_dispatch
invoke 2 dev build --help
assert_no_dispatch
invoke 2 dev build range-web gc
assert_no_dispatch
invoke 2 dev install unexpected
assert_no_dispatch
invoke 2 dev check rust ainigma-range-api unexpected
assert_no_dispatch
invoke 2 dev repair
assert_no_dispatch
invoke 2 dev repair nix unexpected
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
invoke 0 dev logs docs
assert_command "$checkout" journalctl --user -u "ainigma-$key-docs.service" -n 100 --no-pager
invoke 0 dev build
expected=$(
  printf '%q ' "$checkout" cargo build --locked --workspace --features ainigma-sandbox-worker/dev-podman
  for site in teaching range-web docs; do
    case $site in
      teaching) dir=apps/web ;;
      range-web) dir=apps/range-web ;;
      docs) dir=docs ;;
    esac
    printf '\n'
    printf '%q ' "$checkout" vp -C "$dir" run build --outDir "$web_cache/$key/$site/dist"
  done
  for dir in packages/range-evaluation-runner cyber-range/client; do
    printf '\n'
    printf '%q ' "$checkout" vp -C "$dir" exec tsc --noEmit
  done
)
[[ $(<"$trace") == "$expected" ]] || fail "unexpected build order or targets: $(<"$trace")"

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
