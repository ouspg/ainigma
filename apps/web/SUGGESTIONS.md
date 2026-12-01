# Web app: suggestions

Review of `apps/web` on 2026-11-10, after the dependency update. Implementation pass on
2026-11-11: each item below says what changed, or why it was decided otherwise.

The foundations are in good shape and the suggestions build on them rather than replace them: one
typed route registry assigns every Astro pattern a security and cache policy, authorization keys on
the matched pattern and never the pathname, request bodies and outbound calls are bounded, cookies
have one policy, and course assets are served only from a build-time allowlist.

## At a glance

| #   | Suggestion                                                | Status                    |
| --- | --------------------------------------------------------- | ------------------------- |
| 1   | Add a Content-Security-Policy for HTML pages              | Done                      |
| 2   | Stop handing the full access token to browser code        | Decided: keep, CSP covers |
| 3   | Keep the magic-link branch out of the production callback | Done                      |
| 4   | Constrain the file-preview HTML sink                      | Done                      |
| 5   | Validate configuration once, and fail closed              | Done, without `astro:env` |
| 6   | Run the web checks in CI                                  | Deferred                  |
| 7   | Break up `AssignmentWorkspaceIsland`                      | Done                      |
| 8   | One browser API client instead of three                   | Done                      |
| 9   | Converge the two answer-submission paths                  | Done                      |
| 10  | Split `routes.ts` by concern, parse every param there     | Done                      |
| 11  | One logger                                                | Done                      |
| 12  | Split the behaviour baseline test                         | Done                      |
| 13  | Make the bundle budget a ratchet                          | Done                      |
| 14  | Dependency follow-ups                                     | Open                      |
| 15  | Cut the client JavaScript Astryx 0.7 added                | Open (next)               |
| 16  | Remove the unused bookmark RPC from the database          | Open (new)                |
| 17  | Host handling after the Astro 7.4 adapter change          | Checked: no change needed |

## Security

### 1. Content-Security-Policy — done

The policy lives in `security.csp` in `astro.config.mjs`, the one place its allowances are listed.
Astro hashes each inline script it emits and puts the same hash set on every page, so
`ClientRouter` soft navigation keeps working. SSR pages get the policy as a response header,
prerendered pages as a `<meta>` tag.

- `script-src 'self'` plus hashes. The inline appearance script moved to
  `src/scripts/appearance-boot.js`; BaseLayout inlines it verbatim and the config hashes the same
  file, so the hash cannot drift. Per-build values reach it through a data attribute.
- `style-src 'self' 'unsafe-inline'`, because Shiki and Astryx write style attributes. Style
  injection is far weaker than script injection.
- `connect-src 'self'` plus the Supabase origin (HTTP and WebSocket) for Realtime, derived from
  `PUBLIC_SUPABASE_URL`; without it the policy stays same-origin.
- `default-src 'self'`, `object-src 'none'`, `base-uri 'none'`.
- `form-action` is omitted: browsers check it on every redirect after a form post, so it would
  have to list the Supabase and GitHub OAuth hops behind `/auth/start`. Framing stays with the
  edge's `X-Frame-Options` (`frame-ancestors` is ignored in a `<meta>` policy).
- The postbuild check (`scripts/client-bundle-baseline.mjs`) fails when a prerendered page has an
  inline script its policy does not allow.

Why in Astro rather than at the edge: only the app knows the hashes of its inline scripts. An nginx
header could allow them only with `'unsafe-inline'`, which removes most of the XSS protection.

Verified on a production build against local Supabase: every SSR and static page carries the
policy, all inline scripts are allowed, islands hydrate, Realtime connects, the appearance script
applies the stored theme, file previews render, and three `ClientRouter` navigations raised no
violations. `astro dev` sends no policy, so CSP changes must be checked on a production build.

### 2. Access token in browser code — decided: keep Realtime, rely on CSP

`/api/activity/realtime-session` still returns the session access token for the private Realtime
channel. A script running on the page can already call every app endpoint with the cookie, so the
token mainly adds off-site reuse until it expires. With item 1 in place an injected script is the
thing to prevent, and the alternatives (an SSE proxy holding long-lived connections, or polling)
add code or load for a small gain. Revisit if the token's scope ever grows beyond the learner's
own RPCs.

### 3. Magic-link branch — done

`/auth/callback` accepts only the OAuth code flow. The dev-only `/auth/local` route redeems the
token hash itself with the request-scoped client and redirects. `test:auth` now stores the seeded
session the way `@supabase/ssr` does and lets the real pipeline refresh, rewrite and revoke it.

The `authLocal` registry entry stays: Astro injects the route only in `astro dev`, the registry
authorizes only patterns Astro selected, and the filesystem test already treats it as the one
explicit development route. Making the entry conditional would make `routes.authLocal` optional
everywhere for no security gain.

### 4. File-preview HTML sink — done

`scripts/build-course-manifest.ts` now builds each preview as a HAST tree and fails the build
unless it contains only `pre`, `code` and `span` elements with Shiki's own attributes. The
serialized output is byte-identical to before.

### 5. Configuration — done, without `astro:env`

The concrete gap is closed: the course-asset endpoint no longer falls back to a cwd-relative
directory. In production it serves only an absolute `AINIGMA_COURSE_ASSET_ROOT` and answers 500
(and logs `course_assets.root_unconfigured`) without one.

`astro:env` was not adopted. Its runtime-read variables must be declared `secret` even when they
are not (`SUPABASE_INTERNAL_URL`, `AINIGMA_COURSE_ASSET_ROOT`), and every test that stubs env
would need its virtual module mocked. Supabase configuration stays owned by
`lib/supabase/config.ts` and feature flags by `lib/features.ts`.

## Clean and understandable

### 6. CI — deferred

Not added in this pass. The checks it would run are unchanged: `check:web`, `test:web`, `build:web`
(which runs the bundle and CSP checks), `npm audit --audit-level=high`, generated-file drift, and
`test:auth` with a local Supabase.

### 7. `AssignmentWorkspaceIsland` — done (955 → 544 lines)

- `lib/assignment-workspace/workspace-state.ts`: one reducer holds the last confirmed workspace,
  whether the latest load failed, the single user request in flight (`refreshing`, `starting`,
  `controlling`), the stop/restart confirmation bound to its instance, and the ticket as
  `hidden | revealing | shown(rotation)`. The six booleans and two reset effects are gone, and a
  ticket that arrives after the lab stopped stays hidden.
- `lib/assignment-workspace/display.ts`: the pure formatting and display rules.
- `islands/workspace/`: `useWorkspacePolling` (discards a poll that resolves after the state
  changed), `useAnnounceWhenShown`, and the connection limits, connection examples, ticket panel
  and downloads sections.

### 8. One browser client — done

`lib/http/json-request.ts` has one `requestJson(path, parse, { body })` returning
`ok | rate_limited | unavailable` with one 15 s timeout. The workspace and activity clients both
use it; the workspace client passes its zod schemas. `parse` is a plain function on purpose: the
activity client keeps small hand-written guards, because it hydrates on every learner page and
zod would add about 25 KB gzip there. An `unauthorized` outcome was not added because no caller
handles it differently yet.

### 9. One answer path — done

`courses/test-course-a/week-01/packet-traces.mdx` now uses `AssignmentWorkspace` (a worksheet for
`packet-triage`, `answerKind="flag"` for `investigation-flag`). The challenge endpoint, its client,
both islands, both content components, `src/data/challenges.json`, the progress hook, the
bookmark helper and the unused Sätteri activity-outline plugin are deleted. The `packet-triage`
seed drops its required bookmark subpart, which no UI can complete any more. Reapply
`supabase/assignment-seed.sql` after the next reset to try the page; the current local database
has no test-course-A assignments.

### 10. Routes — done

`lib/routes/` holds `policy.ts` (vocabulary), `registry.ts` (the file to edit), `resolve.ts` and
`paths.ts`, behind an `index.ts` that keeps every import site unchanged. The registry now parses
the status code (`403 | 404 | 500 | 503`, so `routes.status.path({ status })` is typed) and the
week content location, and pages read them with `requirePageParams` instead of `Astro.params`.
The download endpoint still parses its `output` UUID and query in the handler, because an
invalid endpoint parameter currently answers `offering_not_found`.

### 11. One logger — done

`lib/observability/log.ts` has `logEvent(context, level, event, fields)`, which attaches the trace
ID and accepts only scalar fields, plus `errorFields` and `logOperationError`. Every server
`console.*` call goes through it; three places that logged raw error objects no longer do. The
browser-side ActivityCenter keeps plain console diagnostics.

### 12. Behaviour baseline — done

`src/behavior/harness.ts` registers the module doubles once and owns the fixtures and request
helpers; `pages.test.ts`, `endpoints.test.ts` and `auth.test.ts` import it first. All 35 tests
carried over.

### 13. Bundle-budget ratchet — done

`--write` only lowers budgets and refuses growth; `--write --allow-growth` raises them. The desk
and assignment profiles now count `client:visible` and `client:idle` islands as deferred, which is
when they load. `challengePage` became `assignmentPage`.

### 14. Dependency follow-ups — open

- **TypeScript** is 7.1.0-beta here because `.astro` type-checking needs 7.1. Move to the stable
  release when it ships. The 6.x pins for docs and Pulumi are forced by `@astrojs/check` and
  `@pulumi/pulumi` peers.
- **Supabase CLI 3** needs a session with the local stack running to verify schema sync, type
  generation and the database tests before the major bump.

### 15. Cut the client JavaScript Astryx 0.7 added — open, next

Astro renders Astryx components in `.astro` files to plain HTML, so they cost no JavaScript. The
cost is in the hydrated islands, and most of it comes from a few components whose eager imports
pull in the 0.7 spring animator, gesture host and expanded layer runtime. Measured alone
(minified + gzip, eager code only), 0.6.8 → 0.7.13:

| Component          | 0.6.8   | 0.7.13  |
| ------------------ | ------- | ------- |
| `SegmentedControl` | 30.5 KB | 84.1 KB |
| `Popover`          | 35.3 KB | 69.4 KB |
| `List`             | 43.3 KB | 64.0 KB |
| `MobileNav`        | 37.2 KB | 53.5 KB |
| `TextInput`        | 40.0 KB | 50.5 KB |
| `Button`           | 31.8 KB | 43.5 KB |

Current sizes (gzip): desk 246 KB initial + 137 KB deferred; assignment page 246 KB + 171 KB.
Suggested order, re-measuring with `vp run bundle:baseline` after each step:

1. **Replace `SegmentedControl` and `Popover` inside islands** with native elements: a radio group
   styled as segments, and the HTML `popover` attribute or `<dialog>`. These two pull in the
   animator and gesture host; keep Astryx's tokens so they look the same.
2. **Move static markup out of islands.** Render rows, headings and empty states in `.astro` and
   hydrate only the interactive part.
3. **Hydrate later** where first interaction does not need the island.
4. **Ratchet the budget down** after each step; `--write` now does this by default.
5. **Report it upstream.** The animator and gesture host are static imports even for mouse users.

### 16. Remove the unused bookmark RPC — open (new)

With the challenge endpoint gone, the web app no longer calls `set_my_assignment_bookmark`.
Bookmark subparts remain in the schema (the publisher's bootstrap assignment uses one, not
required), so only the learner-facing RPC and its grant are candidates for removal, through the
declarative schema files.

### 17. Host handling after the Astro 7.4 adapter change — checked, no change needed

The Astro 7.4 Node adapter lets the `Host` (or `X-Forwarded-Host`) header set the request URL only
when it matches `security.allowedDomains`; otherwise the URL falls back to `localhost:<PORT>`, and
the same-origin checks (Astro's `checkOrigin` and the endpoint guard) reject POSTs whose `Origin`
differs. Where this applies:

- **Production and staging:** unaffected. The edge forwards the site host, which is listed.
- **Local compose topology:** unaffected. Nginx proxies to `astro dev`, which builds the URL from
  the Host header directly. With the headers the local edge sends (`Host: 127.0.0.1:8080`), a
  same-origin sign-out returns 200 and the sign-in form post 303, while a foreign `Origin` gets 403.
- **In-process `test:auth`:** was affected, and now sends the production edge host.

A production build served behind a proxy on a host that is not in `allowedDomains` would reject
every POST; add that host to `allowedDomains` if such a deployment is ever created.
