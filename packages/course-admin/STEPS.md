# Production course setup

Run these from the repository root. Keep the production SSH tunnel open in
another terminal:

```sh
ssh -N -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -L 127.0.0.1:15432:127.0.0.1:5432 ainigma-prod-data
```

## Apply Supabase schema (only if reviewed migrations are pending)

This uses the production Postgres administrator password from the encrypted
production environment. It is separate from the user JWT used by course-admin.

```sh
printf 'Production Supabase DB password: '
read -r -s DB_PASSWORD
printf '\n'
export DB_PASSWORD
export SUPABASE_DB_URL="$(node -e 'process.stdout.write("postgresql://postgres.ainigma-v1:" + encodeURIComponent(process.env.DB_PASSWORD) + "@127.0.0.1:15432/postgres?sslmode=disable")')"

vp exec supabase db push --db-url "$SUPABASE_DB_URL" --include-roles

unset DB_PASSWORD SUPABASE_DB_URL
```

## Configure course-admin authentication

Sign in to production as an owner or instructor. In that signed-in browser
session, get the short-lived access token from the browser console:

```js
const response = await fetch("/api/activity/realtime-session", {
  method: "POST",
  headers: { "content-type": "application/json" },
  body: "{}",
});
const { accessToken } = await response.json();
copy(accessToken);
```

Back in the repository terminal, set the production Supabase API and paste the
copied token when prompted. The publishable key is public; the access token is
short-lived and must not be saved in this file or shell history.

```sh
export SUPABASE_URL='https://api.ainigma.ouspg.org'
export SUPABASE_PUBLISHABLE_KEY='sb_publishable_9QZ_mkK3SdjlppwbXukDU8_piqnwH_j'
printf 'Production instructor access token: '
read -r -s SUPABASE_ACCESS_TOKEN
printf '\n'
export SUPABASE_ACCESS_TOKEN
```

## Enable allowlist enrollment and add a single GitHub user

```sh
vp -C packages/course-admin run course-admin mode set \
  --definition software-hardware-security --offering autumn-2026 \
  --mode allowlist_auto

vp -C packages/course-admin run course-admin allowlist add \
  --definition software-hardware-security --offering autumn-2026 \
  --kind external_user_id --value 324234567
```

## Import current GitHub organization members

Requires `gh` authentication with permission to read members of `IC00AJ74`.
The temporary file avoids overwriting the existing `members.json` in the repo.

```sh
members_file="$(mktemp)"
trap 'rm -f "$members_file"' EXIT

gh api --paginate --slurp '/orgs/IC00AJ74/members?filter=all&per_page=100' \
  --jq '[.[][] | {external_user_id: (.id | tostring), external_user_handle: .login}]' \
  > "$members_file"

jq 'length' "$members_file" # review the number of users before importing
vp -C packages/course-admin run course-admin allowlist import \
  --definition software-hardware-security --offering autumn-2026 \
  --provider github --file "$members_file"
```

## Publish the assignment release

The bundled contract currently publishes all five entries: four Week 3
assignments and the Week 4 download assignment. Publication is atomic. The
matching source bundle must already be deployed to the artifact-builder; use
its actual immutable Git commit and SHA-256 digest below, not placeholders.

The publisher CLI requires the dedicated `ainigma_publisher` production login,
not the Supabase admin URL or a user JWT. If that login has not been provisioned,
follow `infra/pulumi/worker-logins/prod.md` first. With the DB tunnel still
running, load the encrypted Pulumi output into this shell without printing it:

```sh
export AINIGMA_DATABASE_URL="$(
  cd infra/pulumi/worker-logins
  pulumi stack output publisherCredentials --stack production \
    --show-secrets --json |
    jq -er 'if length == 1 then .[0].databaseUrl else error("expected one publisher credential") end'
)"
```

Set these two values to the provenance for the deployed source bundle, then
publish. The source reference is the deployed artifact location used by the
builder.

```sh
export SOURCE_COMMIT='REPLACE_WITH_40_CHARACTER_GIT_COMMIT'
export SOURCE_DIGEST='REPLACE_WITH_64_CHARACTER_SHA256'

vp -C packages/publisher run ainigma course publish-assignments \
  --contract courses/software-hardware-security/course.toml \
  --offering autumn-2026 \
  --source-commit "$SOURCE_COMMIT" \
  --source-digest "$SOURCE_DIGEST" \
  --source-ref artifact://software-hardware-security/source.tar.zst

unset AINIGMA_DATABASE_URL SOURCE_COMMIT SOURCE_DIGEST
```

The first release omits `--expected-release`; for later releases, pass the
previous `course_definition_release_id` as `--expected-release`. The publisher
command releases every assignment in the contract, so publishing Week 3 also
releases the included Week 4 assignment.

When finished, clear the course-admin token from the shell:

```sh
unset SUPABASE_ACCESS_TOKEN SUPABASE_PUBLISHABLE_KEY SUPABASE_URL
```
