# Ainigma web v3

The third web application concept is a learner-first academic workspace. Its public front page is a
plain informational course directory; after sign-in, the learning desk prioritizes the next activity,
the current week, course progress, and staff updates.

## Run it

From the repository root, follow the [teaching setup](../../infra/dev/README.md#teaching).
The app uses port `4323`. Build and validate with

```sh
./ainigma dev build teaching
./ainigma dev test teaching
./ainigma dev check teaching
```

## Architecture

- Astro owns routing, content loading, and server-rendered reading pages.
- Astro uses hybrid output: public informational routes remain prerendered, while authentication,
  learner pages, and protected MDX course routes render on demand through the Node adapter.
- React islands own stateful interactions such as dashboard filters, mobile navigation, and challenge
  forms. The appearance control uses a small native script and noninteractive header controls render
  entirely on the server.
- Astryx owns the shell and reusable UI primitives. Custom CSS is limited to layout composition and
  uses design tokens.
- Course titles, public directory metadata, and authored material come from the repository-level
  `courses/` collection. Adding a `kind: course` overview file adds it to the front-page directory.
- Every course overview declares an immutable `courseDefinitionKey`. The top-level directory name
  is only its mutable definition slug: renaming a directory must leave `courseDefinitionKey`
  unchanged.
- Course URLs carry the immutable `courseDefinitionKey-offeringKey` pair. The route guard resolves that exact public
  offering, then uses its `track_key` to select the shared MDX definition and its
  nullable `track_release_id` to carry the latest compiler release reached by that
  rolling offering. Before its first release, the offering still renders the deployed definition
  by key. Signed-in viewers receive membership state separately; multiple offerings can therefore
  render one definition without sharing members or release pointers.
- Offering dates live in operational learner/offering data, not in MDX frontmatter, and are shown in
  the learning desk's Course progress list.
- Authenticated learner state comes from the narrowly granted `get_my_learning_workspace` Supabase
  RPC. It derives progress from durable task records and reads offering schedules and course
  announcements from Postgres. Local examples belong in `supabase/seeds/*.template.sql`; the web app
  has no fallback learner-state fixture.
- Expected answers are published separately to Postgres and are never
  part of the web metadata or production bundle; the task RPC is the authoritative evaluator.

## Main routes

- `/` — public academic front page
- `/about/` and `/privacy/` — public service-information placeholders linked from the home-page footer
- `/desk/` — cross-course learning desk shown after sign-in
- `/staff/` — teaching staff workspace for course rosters, stage grades, and attempts
- `/activity/` — persistent learner history for announcements, generated artifacts, and lab events
- `/courses/[offering-key]/` — one offering's progress and course map
- `/courses/[offering-key]/[week]/` — week overview for that offering
- `/courses/[offering-key]/[week]/[task]/` — task workspace
- `/courses/[offering-key]/[week]/readings/[reading]/` — week reading material
- `/courses/[offering-key]/announcements/` and `/materials/` — offering resources
- `/login/` — Supabase GitHub OAuth entry point

## Teaching staff workspace

Sign in through the existing GitHub flow and open `/staff/`. Select an offering where you hold an
active owner or staff membership. Filter the roster by name, role, and membership status. Filter
Grades and Attempts by task key. Grades shows recorded stage credit and Attempts includes pending
reviews. Open an attempt to inspect its outcome, retained answer if available, and recorded feedback.

The route is server-rendered with private, non-cacheable responses. It uses the request's verified
Supabase session, and each data RPC independently authorizes access to the selected offering.
The [data adapter](src/lib/teaching-staff/data.ts) owns the typed RPC boundary.
The [workspace](src/components/staff/StaffWorkspace.astro) renders the available read-only views.

The shared public footer is intentionally rendered only on the signed-out `/` surface. The About
and Privacy policy placeholders remain direct informational routes without the learning-desk chrome.

English is the default locale and keeps the routes above unprefixed. Finnish is currently behind
the `PUBLIC_FEATURE_FINNISH` build-time flag because the learner instructions do not yet have
Finnish versions. Set it to `true` to generate matching `/fi/...` paths and expose the language
control. Astro handles locale routing and fallback; shared application copy lives in
`src/lib/i18n.ts`, while each Astryx shell is provided the official `fi-FI` Astryx message catalog.
Next-activity recommendations are separately hidden by default with
`PUBLIC_FEATURE_NEXT_ACTIVITY`; set it to `true` to expose them on the learning desk and course
overview. Feature definitions and defaults live in `src/lib/features.ts`; `.env.example` documents
the local switches.

Supabase GitHub OAuth uses a browser client to begin sign-in and an on-demand Astro callback to
exchange the PKCE code into a cookie-backed session. Middleware validates token claims before
serving `/desk/`, `/activity/`, or `/announcements/`. Course material is public, while its learner
state and interactive controls remain authenticated and membership-gated. The MDX collection is
still compiled at build time, and database authorization remains enforced by grants, RLS, and
narrowly granted RPCs. The public front page deliberately reads no learner progress data.

For local front-end development, set `PUBLIC_AUTH_MODE=local` in `apps/web/.env.local`. The login
page then shows the seven personas defined by `supabase/dev-personas.json`, covering empty, pending,
single-course, multi-course, staff, and owner states. Choosing one posts to the loopback-only
`/auth/local` endpoint, which uses the server-only
Supabase Auth Admin key to generate a one-time magic-link token and redeems it in that same
development-only route, writing the same httpOnly session cookies as the GitHub callback. The
production `/auth/callback` accepts only the OAuth code flow. This tests the real Supabase session, middleware,
RLS, and RPC path without adding product email/password authentication. It does not replace a real
GitHub OAuth test. The endpoint and picker are injected/loaded only during `astro dev`; they are not
part of the production route manifest or production client bundle.

See `../../supabase/README.md` for the GitHub OAuth App callback, local secrets, and Supabase CLI
commands. The browser receives only the Supabase URL and publishable key from `.env.local`; GitHub
and Auth Admin/service-role secrets must never use Astro's `PUBLIC_` prefix.

## Course manifest

Course entry IDs are canonical: an `index.mdx` file has its directory's ID, while every other entry
has its extension-free path. `./ainigma dev run @ainigma/web#course:generate` validates all course frontmatter and structure
before updating the committed manifest. CI or reviewers can use `./ainigma dev run @ainigma/web#course:check` to reject drift
without rewriting the file. The manifest is derived output and must not be edited directly.

The generator rejects missing or nested course/week overviews, orphaned week content, readings
outside a week's `readings/` folder, mismatched course-page filenames, duplicate definition keys,
week numbers, pages, and entry IDs. Catalogs use `catalogOrder`; weeks use `weekNumber`; page,
task, and reading `order` fields independently control their local navigation order.

Task files are authored next to their week under
`tracks/<track>/<week>/assets/`. Frontmatter paths are relative to that directory, for example
`assets/src/example.c`. The manifest generator validates the file, rejects traversal and escaping
symlinks, renders only explicitly marked small text files for previews, and compiles the exact
allowlisted download URLs into the server manifest. The Astro `/course-assets/[...path]` endpoint
looks up only those generated URLs and streams the corresponding authored file; it never searches a
directory based on request input. Production config supplies the read-only course source root via
`AINIGMA_COURSE_ASSET_ROOT`, which must be an absolute path; without it the endpoint answers 500
rather than guessing a directory from the working directory.

The endpoint owns the download policy (`application/octet-stream`, attachment disposition,
`nosniff`, restrictive CSP, same-origin resource policy, and bounded caching). Nginx keeps the
same `/course-assets/` prefix as defense in depth, but the application remains safe if that edge
override is removed. The Astro Node process is still loopback-only in deployment.

## Question worksheets in MDX

`TaskWorkspace` accepts an optional `worksheet` for tasks with several short answers.
Keep its frontmatter workspace at `placement: inline`, then place the component where the questions
belong in the lesson:

```mdx
import TaskWorkspace from "@course-components/TaskWorkspace.astro";

<TaskWorkspace
  taskKey="document-analysis"
  worksheet={{
    title: "Document investigation",
    description: "Download your files and record the evidence you find.",
    sections: [
      {
        title: "PDF analysis",
        description: "Follow the action from its trigger to its target.",
        questions: [
          {
            stageKey: "suspicious_file",
            question: "Which file is suspicious?",
            description: "Compare the documents in your generated set.",
            placeholder: "PDF filename",
            hint: "Include the extension; leave out the directory path.",
          },
        ],
      },
    ],
  }}
/>
```

Titles and questions are required. Section descriptions and question descriptions, placeholders,
and hints are optional plain text. Each `stageKey` must appear once and match an existing server
answer; the worksheet must cover the complete set. A mismatch disables submission and shows an
explanation. Do not put expected answers or evaluation rules in MDX.

Sections and questions use the authored order, while answers can be submitted independently.
Questions stay visible after acceptance, with section counts and overall progress. The accepted
value remains visible only in the current page's memory; revisiting restores the saved acceptance
status without retrieving or storing answer text. Visitors can read the questions before signing
in, while file preparation, downloads, and submissions retain the normal course access checks.
Tasks without a worksheet keep the standard submission form.

## Routes and access policy

`src/lib/routes/registry.ts` is the review surface for application routes. Each typed contract
co-locates its Astro route pattern, canonical path builder, validated parameters, page or endpoint
kind, access/cache/shell profile, and endpoint methods. Pages and endpoints read those parsed
parameters (`requirePageParams`, `requireEndpointRequest`) instead of `Astro.params`. The policy
vocabulary lives in `policy.ts`, the resolver in `resolve.ts`, and localized links in `paths.ts`.
Pages render per request (`output: "server"`); only the static public pages opt in with
`export const prerender = true`, and a route test fails if a page whose policy is private
prerenders or a static public page stops prerendering. Middleware resolves Astro's selected
`context.routePattern` in O(1) and never authorizes by reparsing the request pathname. A filesystem
test rejects missing, duplicate, or wrongly classified route registrations; only the explicit Astro
image and server-island patterns bypass application policy. Components and data adapters must use
`routes.*.path()` instead of constructing internal URLs. The authenticated workspace RPC returns
operational course offerings keyed by stable `offeringKey` values. Each offering carries a
`courseDefinitionKey` and `courseDefinitionReleaseId`; the catalog maps that authored identity to
the current definition-directory slug and rejects offering/workspace release mismatches before
loading MDX. A null release is the valid bootstrap state before a rolling offering's first release.

`src/middleware.ts` composes one ordered Astro middleware pipeline for route resolution, tracing,
response policy, endpoint access, viewer loading, and route-context loading. Page behavior is selected by one
exhaustive profile-to-controller map in `lib/middleware/page-context.ts`; route path strings are not
duplicated in access logic. This is a rendering boundary, not the database authorization boundary:
every read or mutation must still be constrained by Postgres grants, RLS, or a narrowly granted RPC.
Rendered pages receive one discriminated `routeContext` value, so anonymous, authenticated learner,
and course data cannot be assembled from unrelated optional fields.

Production HTML carries a Content-Security-Policy from `security.csp` in `astro.config.mjs`, the
one place its allowances live. Astro hashes every inline script it emits; the inline appearance
script is `src/scripts/appearance-boot.js`, hashed from that file, so edit it there. Styles allow
inline because Shiki and Astryx write style attributes, and the only cross-origin connection is the
Realtime socket to `PUBLIC_SUPABASE_URL`. `astro dev` sends no policy, so check CSP changes on a
production build; the postbuild check fails if a prerendered page has an inline script its policy
does not allow. The edge keeps framing (`X-Frame-Options`) and the other response-wide headers.
Server logs go through `logEvent` in `lib/observability/log.ts`, which attaches the trace ID and
accepts only scalar fields; errors pass through `errorFields`.

Endpoint policies enforce authentication, narrow course membership, mutation origin, and body media
type in `lib/middleware/endpoint-access.ts`. Handlers consume the typed request context through
`lib/http/endpoint.ts`; course parameters are validated during route resolution. JSON and auth form
bodies share a byte-limited reader with a ten-second deadline in `lib/http/request-body.ts`.
Resource-specific authorization remains visible beside the operation and remains enforced by its
RPC/RLS contract. Sign-out is a same-origin server endpoint and revokes only the current session.
The pipeline owns one Supabase SSR client across loaders, endpoints, sign-out and rewrites. It carries its cookie cache-safety headers through middleware
to redirects, endpoint responses, and rendered pages without weakening a route's `no-store` policy.

Course pages use the `publicCourse` profile: authored material is public, but learner workspace,
progress, identity, and enrollment state are loaded only for an authenticated viewer. Interactive
submissions remain signed-in operations and are authorized again by their server endpoint and
Supabase RPC/RLS policy; hiding a client component is never the security control.

Supabase clients use the CLI-generated types exported by `@ainigma/supabase-types/public`. After a
local schema change and reset, regenerate them from the repository root with `./ainigma dev run supabase:types`;
do not edit the generated files by hand. JSON-returning RPCs are additionally validated at runtime
because their generated return type is necessarily the broad `Json` type.

The activity view reads an immutable database event log; the web adapter does not invent fallback
activity. Each event kind has a constrained relational target, currently a task generation
or a course repository, while the per-learner clear cursor remains separate from the event log. A
future “ready for review” action should first have an authoritative relational record, then add its
own typed activity target and event kind instead of placing polymorphic identifiers in JSON. The
agenda remains empty until it has a durable database event projection.

The shell supports light and dark modes, a resizable desktop course rail, a mobile navigation drawer,
and a reading outline that disappears when space is constrained.

Production builds verify the checked-in raw and gzip client-JavaScript snapshot for representative
public, authenticated, and task routes. `./ainigma dev run bundle:baseline` reruns that check.
`./ainigma dev run bundle:baseline:update` only tightens budgets to the measured size plus 10 %; to raise one
after inspecting an intentional bundle change, run
`./ainigma dev run bundle:baseline:update --allow-growth`.
The reported zero-byte profiles mean no external hydrated module graph; they do not mean the HTML
contains zero JavaScript. Static pages retain a small native inline appearance script.
`src/behavior/` (`pages`, `endpoints` and `auth` tests over one shared `harness.ts`) similarly locks
down route, authentication, cache, and same-origin behavior while the remaining middleware phases
are refactored.

From the repository root, run `./ainigma dev test auth` to verify real local Supabase
session rotation and the built Astro request pipeline. The seeded local Supabase stack must already
be running. These tests sign a seeded persona in with a one-time magic-link token, store the
session as @supabase/ssr cookies, and clean up only their new session; they do not start a server or reset data. The Astro test checks activity
reuse, refreshed cookies through a rewrite, endpoint protection and sign-out. On PostgREST 16.2 it
also reports the known `JWT issued at future` error, verifies the private 503 preserves the session,
and allows at most two new GET requests after that exact error. Other failures fail the test. This
test-only handling can be removed once the local stack includes the upstream fix in 16.3 or later.

`./ainigma dev run bench:auth` builds the app and benchmarks 17 real request scenarios against that same
local stack. It requires the `multiCourseParticipant` persona to have a published, authored course and
task; it does not publish content or start task instances. The report includes local
latency, an additional 100 ms per RPC to expose serial dependencies, four concurrent desk requests,
and separate counters for middleware passes, client construction and claims verification. Responses
are fully consumed, while cookies, tokens and response contents are excluded from the report.
Set `AINIGMA_AUTH_BENCHMARK_OUTPUT=/tmp/ainigma-auth-benchmark.json` to retain the detailed JSON,
and optionally `AINIGMA_AUTH_BENCHMARK_SAMPLES=20` (5–50; default 20). Known PostgREST clock failures
are reported separately from successful-request percentiles. These are local handler measurements;
they exclude browser hydration, the listening server/proxy and production network conditions.
