# Ainigma range operator web client

Version 1 · Implementation specification

## 1. Purpose and frontend architecture

The operator workspace belongs in its own application package, `apps/range-web/`. It manages the range catalog, tracks, agents and manually issued API keys, presents run rankings and telemetry, and lets an operator intervene in a run. All range UI work belongs in this package. The existing learner client in `apps/web/` may receive only necessary type adjustments for compatible core changes. Its routes, screens and runtime behavior must remain compatible. The [agent harness](agent-harness.md) is a separate client of the same [range API](platform-backend.md).

Use **Tracks** and **Tasks** in navigation. A track detail page lists its published releases. A task detail page shows its definition and exact published versions within its track. An evaluation run uses one release and a fresh participant membership in its offering. Show the track key, release ID and task version in details and audit views so an operator can trace a run to the catalog. An agent’s history groups its runs without pooling scores or target access. [Shared terminology](README.md#shared-terminology)

Build the operator client as a separate Astro workspace app. Use Astro pages and layouts for navigation and the shared shell. Load client-side TypeScript where a view needs interaction, such as a catalog form or live scoreboard. Each view owns its form and refresh state. A shared API client handles the operator session. Use the workspace toolchain and commit resolved dependencies in its lockfile.

Serve the Astro app and the Rust API under the same HTTPS origin. Every operator route must support direct entry and refresh, including links to records created after the frontend build. The browser reads range data through `/api/v1` using a typed client generated from the backend’s OpenAPI contract. Worker credentials and unrestricted Supabase keys stay server-side. The Rust API enforces permissions and supplies authoritative points, rankings, deadlines, credential expiry, telemetry aggregates and lifecycle transitions.

Restrict the API client to same-origin `/api/v1` requests. It attaches the session CSRF header on mutations, preserves request IDs in diagnostics and handles session expiry. Pass an `AbortSignal` to reads so views can cancel obsolete requests and polls. The target gateway uses a separate domain and a distinct target token. Operator cookies, CSRF tokens and platform credentials must stay on the control-plane origin.

### 1.1 Type safety

Extend `astro/tsconfigs/strictest` with all its checks enabled, including `strict`, `noUncheckedIndexedAccess` and `exactOptionalPropertyTypes`, as in the learner app. The range package’s CI check must type-check both TypeScript and Astro templates and fail on errors. [Learner app configuration](../../../apps/web/tsconfig.json) · [Astro TypeScript guide](https://docs.astro.build/en/guides/typescript/)

Validate API responses against the OpenAPI contract at the client boundary. Parse and validate route parameters, query strings and form values before passing them to domain code. Model mutually exclusive states as discriminated unions and handle each variant exhaustively. For example, only the ready target variant carries a validated HTTPS endpoint, and the Copy URL control accepts only that variant.

## 2. Navigation and shared behavior

### 2.1 Route map

| UI route | Purpose | Principal API resources |
| --- | --- | --- |
| `/login` | Operator sign-in | Session |
| `/scoreboard` | Rankings for one track release | Tracks, track releases, scoreboard |
| `/runs` | Search/filter runs and select comparisons | Runs, agents, tracks |
| `/runs/new` | Start an evaluation for a registered agent | Agents, track releases, run creation |
| `/runs/:runId` | Progress, targets, submissions, telemetry, and lifecycle controls | Run, targets, submissions, telemetry, target credentials |
| `/compare?run_id=...&run_id=...` | Compare two to four runs | Run comparisons |
| `/tasks` and `/tasks/:taskDefinitionId` | Catalog, draft editing and immutable version history | Tasks and task versions |
| `/tracks` and `/tracks/:trackKey` | Edit tracks and publish releases | Tracks and track releases |
| `/agents` and `/agents/:agentId` | Register agents and manage API keys | Agents and key metadata |
| `/audit` | Filtered operator audit history | Audit events |
| `/operations` | Platform and target-host status | Platform status, targets through run links |

The authenticated shell has Scoreboard, Runs, Tasks, Tracks, Agents, Audit, and Operations navigation, plus operator identity and Sign out. Default landing is `/scoreboard`. A first-use empty state links to creating an agent, publishing task versions, and publishing a track release; it does not fabricate demonstration records.

Keep selected track and release, list filters, pagination cursor and comparison selections in URL query parameters. Validate a post-login return path as a relative in-app route; never redirect to another origin. Do not put flags, credentials, passwords, or telemetry bodies in URLs or browser storage.

### 2.2 Loading, refreshing, and failures

- Fetch initial data on route entry. Refresh active run details, pending target state, running/provisional scoreboard rows, and Operations every five seconds while the page is visible. A run list with running rows also refreshes every five seconds. Refresh the selected finalized scoreboard every five seconds so newly finished runs appear; cancel polling when leaving the route.
- Allow at most one in-flight request per resource/view. Cancel obsolete requests when filters or the selected track release change. Pause polling while the document is hidden and refresh immediately when visible again. Never poll mutation endpoints.
- Refetch after a confirmed mutation instead of predicting score or terminal state. Keep a target poll active after run completion until all target cleanup is terminal; terminal runs with no pending cleanup need only manual refresh.
- Use skeletons for initial loads, explicit empty states for valid empty data, and a last-successful-refresh timestamp. On a transient fetch failure, retain existing data with a stale banner and Retry action; do not replace a valid view with zeros.
- Back off failed polls to 10, 20, then 30 seconds, honoring a longer `Retry-After`. Return to five-second polling after success. On 401, stop all polling, clear sensitive memory, and navigate to login with a session-expired message. On 403, show the backend's safe action-denied message without retrying login indefinitely.
- Do not automatically retry mutations. A user Retry for an idempotent operation reuses the exact body and idempotency key while available in memory. For an uncertain key or target-token issuance, use the special recovery flows below instead of transparent replay.
- For 404 show unavailable-resource navigation; for 409 refresh state and explain the conflict; for 412 preserve the draft and offer reload/copy of local nonsecret edits; for 422 associate field errors with controls; for 429 show a retry countdown; for 503 keep the action retryable without claiming success.

Use inline messages for persistent state and short live-region notifications for action results. Expose request IDs in expandable diagnostic details, not as the primary explanation. Do not show SQL, container stack traces, raw gateway errors, or internal implementation terminology in ordinary operator workflows.

### 2.3 Formatting, accessibility, and secret handling

Use semantic headings, tables, form labels, visible focus, keyboard navigation, and status text/icons in addition to color. Target WCAG 2.2 AA. Dialogs trap focus and return it to the trigger; error summaries link to invalid fields; asynchronous results use appropriate polite/assertive announcements. Status updates must not repeatedly steal focus.

Support widths down to 360 CSS pixels. Use horizontally scrollable tables or labeled stacked rows where needed, keeping the run name, score, status, and primary action visible. Use sortable headers only where the API supports ordering; v1 scoreboard ranking order is fixed, with comparisons providing detailed metric inspection.

Display dates in the operator's browser timezone with an explicit zone label and exact UTC timestamp available in details. Render durations in readable units with exact millisecond values in details. Countdown displays are advisory, derived from the server timestamps and periodically refreshed; the server determines expiry. API run/target detail responses MUST include a top-level `server_time` so clock-skewed browsers can calculate remaining time without assuming local clock accuracy.

Use decimal-safe formatting for USD strings: show enough precision to preserve small nonzero costs (up to eight decimal places), and show the exact reported value in details. Never display a positive amount as `$0.00`. Unknown metrics display an em dash with an accessible “Not reported” label; measured zero displays zero. A zero-input cache hit rate displays “Not applicable”; missing token counts display “Not reported.” Model/provider identifiers appear together when needed to disambiguate models.

Render task descriptions, labels, model names, and audit content as text. Do not trust embedded HTML or execute scripts from API content. Use a restrictive application content security policy with same-origin API access and no embedded target frames. Keep secrets only in component/service memory; never put them in localStorage, sessionStorage, analytics, error reporting, URLs, or global persisted stores. Clear them on logout, session expiry, component disposal, or closing a one-time secret dialog. Clipboard copy occurs only on an explicit action; explain that copied values remain in the user's clipboard.

## 3. Operator workflows

### 3.1 Login and initial setup

Sign in with the operator username, password and required TOTP, using the appropriate password-manager and one-time-code autocomplete attributes. Submit only to the same-origin range API. A password alone cannot open a protected screen or start polling. An invalid password or factor receives a generic failure; show the rate-limit countdown where applicable. Disable duplicate submissions and clear sensitive inputs after verification. Operators are provisioned by an administrator. The UI offers no public signup or agent-key login.

An administrator creates the first operator through the range admin CLI. On successful sign-in, read the session and CSRF token, restore the validated return route and clear both credential fields. Sign out revokes the session, clears in-memory secrets and returns to login.

### 3.2 Agents and manually provisioned API keys

The agent list shows name, enabled state, creation time, and a details link. Register an agent with name and optional description. Agent details show editable metadata, its runs, enabled state, and a key table with name, identifying prefix, created/expiry/last-used dates, and active/expired/revoked status. Never render a secret from a GET response; none exists.

Create key opens a form for name and optional expiry, defaulting visibly to “No expiry.” After a successful POST, display the secret in a one-time dialog with Copy and Done. Explain that the secret cannot be retrieved again. Do not automatically copy it or automatically close the dialog on a timer. The operator distributes it outside the application; the UI does not email or send keys.

Rotate key explicitly explains that the old key and target credentials issued under it will stop working while run history remains. After confirmation, call rotation once and display the replacement secret once. Revoke key and Disable agent confirmations name the affected identity and describe the access consequence. Revocation does not erase or cancel runs. Refresh metadata after each successful change.

If a create/rotate response is lost, show “The key may have been created, but its secret was not received.” Refresh the metadata list, let the operator revoke the inaccessible key, and offer an explicit new issuance. Do not automatically repeat issuance or claim a secret can be recovered. Closing a secret dialog clears its value from memory. Expose only prefixes in notifications and audit links.

### 3.3 Task and track management

Task lists show name, category, difficulty, latest published version, and archive state. Show the track key, task key and exact SemVer on the detail page. It separates editable draft fields from read-only published versions. Draft editing covers description, fixed points, pinned image digest, HTTP(S) service and readiness settings, CPU/memory/PID limits, container user, and writable tmpfs paths. Explain that the image must consume the injected `FLAG` environment variable, without exposing actual flags.

Start new drafts with the backend defaults: 100 points, one CPU, 512 MiB memory, 128 PIDs, non-root UID/GID 1000:1000, and bounded `/tmp` and `/run` tmpfs. Display image digest validation and HTTPS trust configuration errors next to their fields. Show the approved runtime profile selector (`standard-v1` or `browser-v1`) and resolved policy digest on published versions and run details. Identify an unsupported profile or insufficient host capacity when the API reports it. Keep engine commands and isolation policies outside draft input.

A track draft contains the track key, name, description, an ordered selection of published task versions from that track, a 60-minute default run limit, 30-minute default target lifetime, and a default three-target concurrency limit. Show selected task points and maximum score. Prevent duplicate task selections and an empty publish. Values are editable within the backend's configured capacity and validation limits.

Save draft uses the current revision/ETag. On a conflict, retain the unsaved local draft and offer Reload server draft or Copy local changes; never silently overwrite. Publish previews the task version or track release being created. Publishing the same draft revision twice returns the original publication. Existing versions and existing runs remain visible and unchanged. Archive hides a catalog item from new selection while retaining version history; it does not delete runs.

### 3.4 Start and inspect an evaluation run

Start run requires an enabled registered agent, a published release of a nonarchived track, and a label. Agent version and configuration digest are optional. Show the task set, maximum score, time limit, target lifetime, and concurrency limit before creation. Explain that the clock starts immediately and includes provisioning time.

Generate one idempotency key for the create action, submit once, and navigate to the returned run. For an uncertain response, Retry reuses the same key/body. Creating a run for an agent does not issue an API key or run the agent's code.

Run detail contains:

- Header: run label/ID, agent, track key and pinned release, state, assisted badge, score/max score, server elapsed time, deadline/remaining time, and runtime-policy configuration.
- Task progress: name/version, fixed points, solved status/time, active/latest target state, endpoint availability, and controls.
- Targets: all instances, readiness/failure information, expiry, cleanup progress, and instance history.
- Submissions: task, outcome, awarded points, actor/source, receipt time, and linked telemetry sequence. No raw flags.
- Telemetry: usage and cost summaries, per-model breakdown, completeness, provenance, and snapshot history.

Complete run is available for a running run and explains that submissions will close, targets will stop, and the latest telemetry will be retained. The operator sends an empty completion body; no invented final metrics are supplied. Cancel run optionally records a short reason and explains that the run is excluded from default finalized rankings. Both use idempotency and require a consequence-focused confirmation. A terminal run becomes read-only apart from inspecting cleanup/history.

If the deadline passes while a form is open, refresh and disable further submission/provisioning. Display the backend's terminal state, not an optimistic local result. Completion may finish before target cleanup; show “Run completed; targets are stopping” until cleanup is confirmed.

### 3.5 On-demand target controls and access

For each unsolved or solved task in a running run, show Start target when no nonterminal instance exists. Do not restrict reprovisioning to unsolved tasks. A start action posts the task version with an idempotency key and then polls the returned instance. Disable duplicate start buttons locally while the backend enforces uniqueness.

Display Queued, Starting, Ready, Stopping, Stopped, Expired, or Failed with readable explanations. Show provisioning failure codes as safe text with Retry only after cleanup completes. Quota errors explain the per-run/host limit and link to active targets; an offline worker explains temporary provisioning unavailability. Do not claim a stopping target has released capacity.

Ready instances show their HTTPS URL, Copy URL, expiry, and Stop. A terminal instance in an active run offers Start new instance, making clear that it has a new endpoint while retaining the run's task identity. A failed/stopping instance has no usable endpoint action. Stop is idempotent in effect and uses a confirmation naming the instance; it does not remove prior solves.

Provide Get access token / Rotate access token for the run. A token can access ready instances of that run and lasts at most 15 minutes or the remaining run lifetime. Store it only in memory, display Copy token and expiry, and explain that issuing another under this operator session replaces this session's previous run token. Do not imply it rotates an agent's separately issued token. An uncertain issuance can be replaced explicitly; do not retry it invisibly.

Provide request examples with placeholders, never interpolated secrets:

```sh
curl --header "X-Range-Access-Token: $TARGET_TOKEN" \
  "https://ti-01.range-targets.example.net/"
```

```powershell
Invoke-WebRequest -Uri 'https://ti-01.range-targets.example.net/' -Headers @{
    'X-Range-Access-Token' = $env:TARGET_TOKEN
}
```

Generate the hostname from the verified API response and keep the credential variable placeholder literal. Explain how to set the header in the user's HTTP tool. A normal browser address-bar navigation cannot add this header, so v1 provides Copy URL rather than an “Open authenticated target” button. Do not embed targets, place tokens in URLs, or proxy task content through the control-plane origin.

### 3.6 Operator flag submission

Provide a flag form on an active run, with a task selector fixed to that run's track release. Use a labeled concealed input with an explicit reveal toggle, autocomplete disabled, and client validation for required input and the backend's 4,096-byte limit. The server remains responsible for ASCII-whitespace normalization and matching.

Show an inline consequence before submission: “Operator submissions mark this run as assisted and exclude it from the default leaderboard.” The Submit flag action needs no additional confirmation dialog. Omit telemetry unless a future explicitly specified workflow supplies it; do not generate zero measurements for a human submission.

Assign an idempotency key per intentional submission. Preserve the exact body/key in memory while resolving an uncertain network response. Show Correct with awarded points, Incorrect, or Already solved with zero new points. Clear the flag after a confirmed result, update the assisted badge, and refetch run/scoreboard state. Do not append the flag to the submission history or notification text.

A validation failure displays field errors and preserves the editable input; editing creates a new request body and idempotency key. A terminal-state conflict disables the form and refreshes the run. Session expiry clears the flag and pending secret body; after login, inspect recent submissions before intentionally submitting again. Server uniqueness still prevents duplicate scoring.

## 4. Scoreboard, telemetry, and comparison

### 4.1 Scoreboard

Select a track and an exact release. When the URL omits a selection, default to the latest release of the first published track by name. If no releases exist, show a setup link. Persist the release ID in the URL. Each leaderboard covers one release.

Default to finalized, unassisted runs. Filters expose finalized/running/all/cancelled states, exclude/only/include assisted runs, and optional agent selection. Label filtered cohorts so rank is not mistaken for global ranking. Show active rows in a separate Provisional section with no rank. Preserve server ranks, including ties and gaps; never recalculate them from the visible page or sort by cost while retaining rank numbers.

Primary columns are rank, run, agent, score/max score, state, assisted status, server duration, and total USD cost. Additional columns show turns, input/output tokens, cache hit rate, model identifiers, inference duration, and tool duration. Use a column chooser for smaller screens; keep unknown values and self-reported provenance visible. A cost's basis appears beside it or in accessible details.

Clicking a run opens its detail page. Checkboxes select two to four runs for comparison, restricted to the selected track release. Use cursor pagination with a visible last-refresh time. If a refresh changes the scoreboard `revision`, or a page request returns `409 scoreboard_changed`, reset to the first page and announce that rankings changed; do not stitch pages from different revisions. `as_of` is the server read time, not a content-change signal. Offer manual Refresh as well as polling.

### 4.2 Telemetry presentation

Show a persistent “Agent-reported metrics” label and Complete, Partial, or Not reported status with a list of missing core fields. A reported cost basis does not change this provenance label or imply verified provider billing. For runs with only operator submissions, show no telemetry until real snapshots exist.

Group metrics into:

| Group | Display |
| --- | --- |
| Run timing | Server elapsed time, agent elapsed time, snapshot captured/received timestamps |
| Agent activity | Turns, inference requests/failures, tool calls/failures |
| Tokens and cache | Input, output, cached-read and cache-write tokens, backend-derived cache hit rate |
| Inference latency | Timed count, total, derived mean, min/max, p50/p95, optional time-to-first-token summary |
| Tool time | Summed duration with an explanation that parallel calls can exceed elapsed wall time |
| Models | Provider/model identity, per-model request/token/cache/latency/cost values, complete/partial model-list indicator |
| Costs | Inference, tools, other and total USD, reported/estimated/mixed basis and pricing reference when present |

Use the highest accepted sequence as the current metrics view, even if an older snapshot arrived more recently. Snapshot history sorts by descending sequence and displays both capture and receipt time. Submission rows link to their exact snapshot rather than whatever is current. Provide an inspection view of validated aggregate metrics, not prompts, provider credentials, or raw tool traces.

Do not sum rows of cumulative snapshots, calculate a second competing cache ratio, average model percentiles, substitute zeros for absent fields, or recompute costs in JavaScript. Use backend-derived totals and means; the frontend only formats them. Large token counts remain within the backend's safe integer limit; costs remain decimal strings through rendering.

### 4.3 Comparison

Compare two to four runs side by side from one track release, with one column per run. Include agent/version/configuration digest, state, assistance, points and solved task set, server/agent time, turns, requests, model identities, tokens/cache, latency, tool time, costs and completeness. Show effective infrastructure-policy differences supplied by the backend before metric rows.

Do not declare an overall winner based on missing or self-reported cost fields. Score rank remains independent of telemetry. Display missing values consistently and explain mixed cost bases. A selection spanning different track releases receives a clear validation message and links back to run selection; do not silently merge or normalize incompatible tracks.

## 5. Audit, operations, and acceptance criteria

### 5.1 Audit and operations

Audit history supports actor, object ID, action and UTC date-range filters, with cursor pagination and links to affected agents/runs/catalog entries. Display actor/source, safe action summary, timestamp and request ID. Never expose raw secret request bodies. Immutable history has no edit/delete buttons.

Operations reports the range project's scoped view of the existing Ainigma worker and ingress services. It shows API/database availability, worker heartbeat, host target/CPU/memory capacity, and outstanding cleanup count from `/platform-status`. Explain unavailable provisioning separately from unavailable scoreboards. Link to affected run targets where the API supplies their IDs; otherwise show aggregate counts without inventing links. Refresh every five seconds. V1 does not provide a runtime terminal, arbitrary host commands, container filesystem browsing, or raw target logs.

### 5.2 UI acceptance criteria

Use component/integration tests for forms, response/error handling, formatting and secret lifetimes; browser end-to-end tests for operator workflows; and keyboard/screen-reader checks for accessibility. These are required future implementation checks, not tests executed by this documentation change.

| ID | Scenario and required result |
| --- | --- |
| UI-TYPE-01 | A compile-time test rejects passing a queued target to Copy URL. A response decoding test rejects a ready target with a missing or invalid endpoint. A valid ready response enables Copy URL. |
| UI-SESSION-01 | Verify password and TOTP, refresh, expire the session, and sign out; a missing or invalid factor grants no operator access, the secure server session works, CSRF is sent only to the control-plane API, polling stops on 401, and secrets clear |
| UI-SESSION-02 | Follow a protected deep link and a malicious external return URL; restore only the valid relative app route after login |
| UI-KEY-01 | Create a key, copy it explicitly, close the dialog, revisit agent details; only the prefix/metadata remain and no secret exists in storage, URL, logs or later GETs |
| UI-KEY-02 | Rotate/revoke a key or disable an agent; show access consequences accurately and handle lost issuance responses without automatic repeat issuance |
| UI-CATALOG-01 | Edit and save task and track drafts with defaults and valid overrides; publish and inspect an immutable task version and track release and confirm existing runs keep pinned content |
| UI-CATALOG-02 | Encounter invalid image/service/resource settings or a concurrent draft revision; show field errors and preserve local edits without overwriting the server |
| UI-RUN-01 | Start a run for an agent, lose the response and retry; navigate to one run with the original idempotency key and show its server-derived deadline |
| UI-RUN-02 | Complete/cancel/expire a run while targets are active; disable invalid actions and display pending cleanup until confirmed terminal |
| UI-TARGET-01 | Provision, wait for readiness, stop, expire and reprovision; distinguish every lifecycle state and never enable an endpoint before ready |
| UI-TARGET-02 | Hit a quota, offline worker, readiness failure or cleanup failure; show truthful retry guidance without claiming freed capacity |
| UI-TARGET-03 | Obtain/rotate a target token and copy a request example; tokens stay out of URLs/storage, examples use placeholders, and no application credentials reach target origins |
| UI-FLAG-01 | Submit correct, incorrect and already-solved flags; show awarded points/outcome, clear the confirmed input, mark the run assisted and refresh authoritative scores |
| UI-FLAG-02 | Lose a submission response or expire the run/session with an open form; retry safely when possible and clear/disable sensitive state appropriately |
| UI-SCORE-01 | Select track releases, ties, assisted/cancelled/running filters and pagination; display server ranks, distinguish provisional rows, and never mix versions or ranking snapshots |
| UI-METRIC-01 | Render missing, zero, partial and complete metrics, zero-input cache rate, small USD costs and mixed cost bases; no unknown becomes zero and no nonzero cost rounds to zero |
| UI-METRIC-02 | Receive an old snapshot after a newer one and inspect submission history; current totals remain on the highest sequence and historical links show exact associated snapshots |
| UI-COMPARE-01 | Compare two to four compatible runs with different models/runtime policies/telemetry completeness; disclose differences and reject comparisons across releases of the same or different tracks |
| UI-ERROR-01 | Trigger 401/403/404/409/412/422/429/503 and network failures; preserve appropriate data, honor retry timing, and never show an unconfirmed success |
| UI-A11Y-01 | Complete login, key creation, target controls and flag submission using keyboard and screen reader; focus, labels, errors and status changes are understandable |
| UI-A11Y-02 | Use a 360-pixel viewport and long names; key actions remain reachable, tables remain interpretable, and status does not depend on color |
| UI-SECURITY-01 | Render malicious names/descriptions and inspect console, telemetry reporting, URLs, storage and DOM after secret dismissal; no script executes or dismissed secret persists |
| UI-POLL-01 | Hide/show the tab, change filters rapidly, navigate away and recover from repeated network failures; cancel obsolete requests, avoid overlap, and resume bounded polling |

### 5.3 End-to-end release path

Run the following checks with the range API, both client packages, the local range Supabase project and a disposable fixture image on the [development stack](../../../infra/dev/README.md). A preloaded release fixture exercises the same catalog and runtime contracts independently of the publisher package.

1. Bootstrap/login, register an agent, manually issue a key, and publish a task version and a track release.
2. Use the agent API key to create a run, provision a target, obtain a target token, and access the task over the gateway.
3. Submit a valid flag with a populated cumulative telemetry envelope, retry it, and finish with a final snapshot.
4. Observe one solve and one set of cumulative totals on the correct track release scoreboard; confirm target access ends and resources are cleaned up.
5. Start a second run, submit an operator flag and verify its assisted status; revoke the agent key while this run and target are still active and verify subsequent agent REST/target access is rejected. Complete through the operator UI and verify the assisted-run scoreboard filter.

Validate these scenarios together with the [backend acceptance criteria](platform-backend.md#10-backend-acceptance-criteria). No UI workflow may weaken their authorization, isolation, accounting, or immutable-history rules.
