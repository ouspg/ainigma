# Offering administration

`@ainigma/offering-admin` is the authenticated client and CLI for dynamic,
offering-scoped administration. It calls public Supabase RPCs as the signed-in
owner or instructor; it never accepts a service-role key or direct database
credentials.

The MVP supports:

- setting the participant enrollment mode;
- listing participant access requests;
- adding roster allowlist entries;
- importing GitHub organization member IDs into the roster allowlist;
- approving or rejecting selected requests, or all pending requests.

The package root exports the Zod-validated operations independently of the CLI.
A future admin web application can pass its authenticated Supabase client to
`createOfferingOperations()` and reuse the same generated database types,
validation, and RPC behavior.

## Authentication

Authentication and offering authorization are separate:

```text
Supabase Auth login -> user access token -> active owner/instructor membership -> offering RPC
```

The CLI requires these variables:

```sh
export SUPABASE_URL='http://127.0.0.1:54321'
export SUPABASE_PUBLISHABLE_KEY='...'
read -r -s SUPABASE_ACCESS_TOKEN
export SUPABASE_ACCESS_TOKEN
printf '\n'
```

`SUPABASE_ACCESS_TOKEN` must be the short-lived user JWT for the owner or
instructor. It is not a Supabase CLI personal token, publishable/anon key, or
secret/service-role key. Treat it as a password and do not persist it in the
repository or shell history.

For local development, reset the repository's Supabase stack, sign in as the
seeded `owner` or `instructor` persona, and obtain the current session token from
the authenticated web application. The existing development endpoint can be
called from that signed-in browser session:

```js
const response = await fetch("/api/activity/realtime-session", {
  method: "POST",
  headers: { "content-type": "application/json" },
  body: "{}",
});
const { accessToken } = await response.json();
copy(accessToken);
```

The seeded `instructor` is a member of `test-course-a-local`. For hosted use,
set `SUPABASE_URL` to `https://<project-ref>.supabase.co`, use that project's
publishable key, and obtain the JWT after the instructor signs in through the
configured Auth provider.

## CLI

The CLI uses the publisher/compiler CLI library for parsing, generated help,
completion, and usage errors:

Pass both `--definition` and `--offering` for every command. For example,
`--definition software-hardware-security --offering autumn-2026` selects the
offering at `/courses/software-hardware-security-autumn-2026/`. The database
stores `autumn-2026` as the offering key and allows another definition to use
the same short key.

When using `vp -C packages/offering-admin`, relative `--file` paths are resolved
from `packages/offering-admin`. Use an absolute path for a file in the repository
root; the shell expands `$PWD` before Vite+ changes directories.

```sh
vp -C packages/offering-admin run offering-admin --help

vp -C packages/offering-admin run offering-admin \
  mode set \
  --definition test-course-a --offering test-course-a-local \
  --mode allowlist_auto

vp -C packages/offering-admin run offering-admin \
  allowlist add \
  --definition test-course-a --offering test-course-a-local \
  --kind email \
  --value participant@example.com

# Bootstrap an offering allowlist from the current GitHub organization members.
gh api --paginate --slurp '/orgs/ORGANIZATION/members?filter=all&per_page=100' \
  --jq '[.[][] | {external_user_id: (.id | tostring), external_user_handle: .login}]' \
  > members.json

vp -C packages/offering-admin run offering-admin \
  allowlist import \
  --definition test-course-a --offering test-course-a-local \
  --provider github \
  --file "$PWD/members.json"

vp -C packages/offering-admin run offering-admin \
  requests list \
  --definition test-course-a --offering test-course-a-local \
  --status pending

vp -C packages/offering-admin run offering-admin \
  requests approve \
  --definition test-course-a --offering test-course-a-local \
  --request-id <REQUEST_UUID>

vp -C packages/offering-admin run offering-admin \
  requests reject \
  --definition test-course-a --offering test-course-a-local \
  --all \
  --reason "Not eligible for this offering."
```

Enrollment modes are `approval_required`, `allowlist_auto`, and `closed`.
Allowlist identifier kinds are `email`, `external_user_id`, and
`student_identifier`. Approving or rejecting every pending request always
requires the explicit `--all` flag.

The GitHub importer accepts only a JSON array of objects. Every object must have
an `external_user_id` containing the positive integer GitHub user ID as a
string. Other object fields are ignored, and duplicate IDs are processed once.
The complete file is validated before any allowlist entry is written. Imports
are safe to rerun because the existing allowlist operation is idempotent.
Run the `gh api` export as an organization member with permission to read
members; otherwise GitHub may return only publicly visible memberships.

## Authorization boundary

The database checks the caller and offering on every RPC. Owners and instructors
can manage participant enrollment, but only owners can add instructors; this CLI has
no instructor-invite command yet. A valid login without an active staff
membership grants no administration access.

`allowlist_auto` approves matching participant requests. It does not create an Auth
identity or bypass external-organization membership verification.
