Good call — the compiler already owns the release plane, so offering birth belongs there. Let me check the existing CLI conventions and what identity resolution the database can actually support before I suggest anything.

Let me check the course definition layout and the schema glossary, since these shape the argument design.

Let me verify one behavior before I recommend it as a default — whether `closed` genuinely blocks enrollment.

Read enough. Here's the design I'd propose.

## 1. Command surface

Offerings are operational state, not authored content, so I'd give them their own top-level group rather than nesting under `ainigma course`:

```
ainigma offering create     # bootstrap: definition + release → offering + owner
ainigma offering show       # read back resolved state
ainigma offering owner transfer   # follow-up, not now
```

Nesting under `course` would be wrong: `ainigma course check/build/publish` operate on `courses/<slug>/` directories, and one definition backs many offerings. `ainigma inspect` (already stubbed) is the read-only reporting home, so `offering show` could arguably live there — but bootstrapping and inspecting the same resource should be adjacent.

## 2. The owner selector — the core question

**Recommendation: one required `--owner` option with an explicit scheme prefix**, parsed by a zod schema into a discriminated union:

```
--owner github-id:12345678
--owner github-login:someuser
--owner email:someone@oulu.fi
--owner auth-user:50000000-0000-0000-0000-000000000001
--owner profile:60000000-0000-0000-0000-0000000000aa
```

| Scheme          | Resolves via                                    | Stability                                         |
| --------------- | ----------------------------------------------- | ------------------------------------------------- |
| `github-id:`    | `profile_identifiers` `kind='external_user_id'` | **stable** — GitHub's numeric id survives renames |
| `github-login:` | `kind='external_user_handle'`                   | mutable; stored **lowercased**                    |
| `email:`        | `kind='email'`                                  | often absent, see caveat below                    |
| `auth-user:`    | `auth_user_links.auth_user_id`                  | exact, no lookup                                  |
| `profile:`      | `profiles.id`                                   | exact, no lookup                                  |

On whether to use `--kind`/`--value` instead (mirroring `offering-ops allowlist add`): I'd go with the prefix. The five kinds have genuinely different domains — uuid vs numeric vs login vs email — so a single `--value` typed as `string` throws away the validation precision the repo is otherwise careful about, and it splits the identity across two options that can disagree. The prefix gives one validated value object, keeps the scheme visible at the call site, and maps 1:1 onto the resolver's `(kind, value)` pair.

**Two caveats that shape the UX, both real:**

- **`email:` is often unavailable.** `sync_auth_identity` only records an email when `identity_data->>'email_verified' = 'true'` (`00_identity_foundation.sql`, ~L419). The repository README already notes a GitHub profile "may therefore start without the university email". So the CLI must not present `--owner email:...` as the primary path.
- **`github-login:` can be absent too.** `sync_auth_identity` raises `ambiguous_external_user_handle` when the handle candidates disagree, and skips the write when there's no candidate — so some users will have an id and email but no handle.

So: document `github-id:` as canonical, offer the others as convenience, and mention `auth-user:50000000-...` in `--help` since it's the only path that works for a seeded local persona.

I'd _also_ accept a raw `<provider>:<id>` form later, but not now — don't design for issuers you don't have.

## 3. `offering create` arguments

```
ainigma offering create \
  --offering security-fundamentals-2026 \
  --definition courses/security-fundamentals \
  --owner github-id:12345678
```

| Option                                              | Required | Default               | Notes                                                               |
| --------------------------------------------------- | -------- | --------------------- | ------------------------------------------------------------------- |
| `--offering KEY`                                    | yes      | —                     | must match `^[a-z][a-z0-9-]{2,127}$` (`courses_offering_key_check`) |
| `--definition PATH\|KEY`                            | yes      | —                     | a `courses/` directory, or a bare definition key                    |
| `--owner SELECTOR`                                  | yes      | —                     | scheme-prefixed; an offering without an owner can't be administered |
| `--code CODE`                                       | no       | frontmatter `code`    | 1–32 chars, trimmed                                                 |
| `--release latest\|UUID\|none`                      | no       | `latest`              | `none` = live-content (NULL release)                                |
| `--status draft\|published`                         | no       | `published`           |                                                                     |
| `--enrollment-mode MODE`                            | no       | **`closed`**          |                                                                     |
| `--verification external_membership\|approval_only` | no       | `external_membership` |                                                                     |
| `--starts-at` / `--ends-at`                         | no       | null                  | ISO 8601                                                            |
| `--external-url URL`                                | no       | null                  | `^https?://`, ≤2048                                                 |
| `--dry-run`                                         | no       | false                 | resolve + print, no writes                                          |
| `--json` / `--pretty`                               | no       | human                 | mirrors `course check`                                              |

**Why `--definition` takes a directory.** `courses/<slug>/index.mdx` frontmatter already carries `courseDefinitionKey` and `code` (`courses/software-hardware-security/index.mdx` has `code: IC00AJ74`), and `apps/web/scripts/build-course-manifest.ts` already validates them at build time. Reading them keeps the definition directory as the single source, so `--code` becomes an override rather than a value the operator must retype. Accept a bare key too, for definitions admitted without a local directory (the `test-course-a`-style fixtures).

**Why `--enrollment-mode` defaults to `closed`, not `approval_required`.** I checked, and `closed` is genuinely fail-closed: `request_course_access` raises `PT403 course_enrollment_closed` _before_ inserting any request. So `published` + `closed` makes the offering discoverable (and `list_available_courses` does return `enrollment_mode`, so the web app can render it accurately) while admitting nobody until an operator deliberately opens it via `ainigma-offering mode set`. That avoids the trap I flagged earlier: a `draft` offering is invisible to `list_available_courses` and returns `PT404 course_not_found` from `request_course_access`, which reads like a bug rather than a policy.

**Why `--release` defaults to `latest`.** Release-backed is the intended steady state; `provision_live_course_offering`'s NULL-release mode is documented as temporary and cannot carry assignments, so it should be opt-in. Note `--release latest` selects the newest release by `created_at desc, id desc` — the same rule `staging_pub/init.sql` already hand-rolls.

**No prompting.** Unlike `deps update`, this must be scriptable — all inputs explicit, zero interaction.

## 4. Flows

**Fresh local bootstrap**

```sh
# Persona must have signed in once; that's what creates the identity rows.
ainigma offering create --dry-run \
  --offering test-course-a-live \
  --definition courses/test-course-a \
  --owner auth-user:50000000-0000-0000-0000-000000000001

ainigma offering create \
  --offering test-course-a-live \
  --definition courses/test-course-a \
  --owner auth-user:50000000-0000-0000-0000-000000000001

ainigma-offering allowlist add --offering test-course-a-live --kind email --value learner@example.test
ainigma-offering mode set --offering test-course-a-live --mode allowlist_auto
```

`--dry-run` earns its place because the dominant failure is "owner has never signed in", and that's discoverable without writing anything.

**Re-run.** Must be a no-op. `provision_live_course_offering` is already retry-safe; `branch_course_offering` is **not** — it does a bare insert and a retry hits the `(course_definition_key, offering_key)` unique constraint. So the new wrapper must implement the verify-then-return guard and report `created: true|false` so scripts can branch.

**Re-run with a different owner.** Must refuse, with a message naming the real operation (`course_offering_owner_conflict` → "offering is already owned; use `ainigma offering owner transfer`"). Ownership is never silently reassigned.

## 5. What has to change in the database first

This is the part that constrains the CLI, so it should be decided before writing either:

1. **`ainigma_publisher` has no direct course-table write access** — only `usage on schema private` plus explicit per-function `execute` grants. The CLI therefore calls one reviewed `security definer` function instead of reading or writing tables itself. This is consistent with the repo's RPC-only rule.

2. **Resolution must be atomic with creation.** Don't have the CLI call resolve-then-create: a handle rename or identifier revocation between two round trips would let the CLI create an offering owned by a profile it resolved a moment earlier. One `private.bootstrap_course_offering(...)` that resolves internally avoids the TOCTOU gap entirely.

3. **The wrapper should delegate, not reimplement.** `branch_course_offering` and `provision_live_course_offering` already duplicate the course + membership + `course_membership_events` insert. A third copy would be a genuine policy duplication — the new function should resolve the owner and then call one of the existing two.

4. **A new selector-kind enum**, since `profile` and `auth_user` aren't `profile_identifier_kind` values: `private.course_owner_selector_kind as enum ('profile','auth_user','external_user_id','external_user_handle','email')`. Precise types at the boundary, matching the repo's style.

5. **A latest-release helper.** `private.latest_course_definition_release(p_course_definition_key)` — currently hand-rolled in `staging_pub/init.sql`, and release selection is already documented as a compiler concern. If `register_course_definition_release` eventually calls `advance_open_course_offerings_to_release`, latest-selection belongs next to it.

6. **Return `jsonb`,** not `uuid` — the CLI needs to echo the _resolved_ owner (profile id, auth user id, matched kind and value), definition key, and release id. An operator typing `github-login:foo` must see which profile that became.

**Failure codes worth defining now**, because the CLI's error text depends on them:

- `owner_identity_not_found` → CLI says: _"No active GitHub identity matches. The user must sign in with GitHub once before they can own an offering."_ (`auth_user_not_found` alone is too cryptic for the common case.)
- `owner_identity_revoked` → distinguishes "wrong value" from "identity was unlinked", which otherwise looks like a typo.
- `owner_selector_ambiguous` → should be unreachable given the partial unique indexes, but stay explicit.

## 6. Connection and the second trust plane

The publisher uses `pg` with a dedicated `AINIGMA_DATABASE_URL`. Its generated login inherits `ainigma_publisher` and cannot `SET ROLE`; the CLI never accepts the generic `DATABASE_URL`. For staging, Pulumi generates the login and a loopback URL used through the reviewed SSH tunnel.

Worth stating explicitly, because it will look like an inconsistency later: **this is deliberately a different trust plane from `offering-ops`.** `offering-ops` speaks PostgREST with a user JWT; the publisher speaks SQL with a restricted publisher capability login. The birth functions aren't exposed over PostgREST and shouldn't be. Don't unify them.

## 7. Sequencing, and two things to verify

**Sequencing:** `register_course_definition_release` currently has **no caller anywhere in the repo** — `ainigma course publish` is a stub (`staticCommands.coursePublish`). So on a fresh database there are no releases, and `--release latest` fails until `course publish` is implemented. Either land `course publish` first, or ship `offering create` with `--release none` as the only working path and add `latest` when releases exist. I'd sequence `course publish` first — it's the smaller piece and it unblocks the steady state.

**Verify before implementing:**

- **The issuer value for GitHub.** `sync_auth_identity` sets `issuer` from `identity_data->>'iss'` falling back to `provider`, so it could be `github` or `https://github.com` depending on the payload. I did not confirm which is actually stored. The resolver needs to match on the real value — either normalize, or accept any issuer and fail closed on ambiguity. Check `select issuer, kind, count(*) from private.profile_identifiers group by 1,2` on a database with real GitHub sign-ins.
- **Whether GitHub numeric ids fit your assumptions.** `normalized_value` is text, so store and compare as text; validate `^[0-9]{1,20}$` in the CLI rather than parsing to a number.

**Out of scope but adjacent:** `offering show`, `offering owner transfer`, `offering release advance` (wrapping `advance_open_course_offerings_to_release`), and instructor provisioning. Instructor provisioning is the one that actually hurts — today there's no public RPC for it at all — but it's a member-management command, not bootstrap.

Want me to write up the DB function signatures and the CLI parser skeleton next, or start with `ainigma course publish` since `offering create --release latest` depends on it?
