# Ainigma range operator app

## 1. Purpose and architecture

The operator needs to answer three questions. Which release and system ran? What did it solve? How reliable and comparable are its measurements? Support the full workflow from publishing a task and issuing an agent key to inspecting a failed trial.

Build a separate Astro workspace app in `apps/range-web/`. Follow [learner compatibility](README.md#shared-core-and-learner-compatibility). All range workflows live in the operator app. The [evaluation runner](agent-harness.md) remains independently usable.

Serve the app and the [range API](platform-backend.md#7-api-contract) on the same HTTPS origin. Use the TypeScript client generated from the API’s published OpenAPI contract. Keep direct database access, worker credentials and provider secrets out of the browser. The server owns authorization, deadlines, eligibility, scores and measurements. Choose navigation, page structure and update mechanisms during implementation.

### 1.1 Type safety

Use [Astro’s strictest TypeScript configuration](../../../apps/web/tsconfig.json). Apply the [shared TypeScript standards](README.md#typescript-standards) and check Astro templates in CI. Validate responses, route inputs and forms at runtime. Model mutually exclusive states explicitly. For example, an accepted provision can still be waiting for a worker. Only a ready, authorized target can have a usable HTTPS endpoint.

### 1.2 Native Astro

**Use Astro’s own features wherever practical.** Build routes, layouts and components with `.astro` files. Use standard page navigation, links, forms, semantic HTML and scoped CSS. Render private views [on demand](https://docs.astro.build/en/guides/on-demand-rendering/) through the generated range API client with the current operator’s session. Keep session data request-scoped and protected responses out of shared caches. Leave authorization and mutations with the Rust API.

Render the first useful view as HTML. Enhance it with small [Astro scripts](https://docs.astro.build/en/guides/client-side-scripts/) or custom elements for live progress, stale response handling and other browser interactions. Keep page navigation and reading results usable without hydration. Introduce a UI framework only for a specific interaction that proves substantially simpler as an [isolated island](https://docs.astro.build/en/concepts/islands/). Document that choice and hydrate only that component. Keep secrets out of serialized props and client state shared across pages.

## 2. Shared behavior

- Support direct entry, refresh and links between the relevant release, agent, run, task, trial and audit record. Restore only validated in-app locations after login. Keep credentials and answers out of URLs.
- Make loading, empty, stale, unavailable and denied states distinguishable. Show stale results only within the same authorized view and label them. Never use stale data to enable a protected action. Discard pending responses and clear protected data when the operator loses access or changes. Refresh live views with bounded work. Cancel obsolete reads, back off on failure and respect server retry guidance.
- Use authoritative responses after writes. Ignore older results arriving late. Keep cleanup and pending metering visible after a run ends. Refresh before allowing work near a deadline. Browser countdowns are advisory.
- Reconcile uncertain writes using [idempotency and recovery](platform-backend.md#idempotency-and-recovery). Never silently repeat a mutation or issue another credential. Expose safe errors and request references. Preserve nonsecret drafts through recoverable failures.
- Use semantic forms and tables, keyboard navigation, visible focus, screen-reader status messages and accessible error summaries. Aim for WCAG 2.2 AA. Use text alongside color and preserve key information on narrow screens. Live updates must not disrupt focus.
- Render untrusted values as text. Use a restrictive content security policy. Keep secrets in memory only for the current action. Clear them on dismissal, navigation, logout and session expiry. Exclude them from browser storage, diagnostics, analytics and automatic clipboard operations.

## 3. Operator workflows

### 3.1 Sign in

Use [operator sessions](platform-backend.md#41-operator-sessions) with password and TOTP. Do not fetch protected data before verification. Send CSRF credentials only to the API origin. End live access on session expiry. Handle an authorization denial without a login loop. A fresh installation should explain how to publish a first release and register an agent without creating sample accounts.

### 3.2 Manage agents and keys

Register and disable agents. Show their runs, key names, safe identifiers, status, expiry and last use. Allow manual creation, rotation and revocation. Reveal a new key once, with explicit copy and dismissal. Explain the effect of revocation on dependent credentials and any bound benchmark trial before confirmation.

If delivery is uncertain, show current metadata and allow the operator to revoke the inaccessible key and explicitly issue another. Existing secrets cannot be retrieved.

### 3.3 Publish tasks and tracks

Separate editable drafts from published history. Show track and task keys, exact versions, visibility, category, difficulty, points, service, readiness, approved runtime profile and resources. Use server-provided defaults and validation. Explain missing publication inputs and stale edits without discarding local work.

Preview the ordered selection, boundaries between development and holdout content, time and target limits, maximum score, trusted source revision, image and policy digests. Publish only a valid [release](platform-backend.md#31-task-and-track-publishing). Preserve immutable history through edits, publication retries and archival.

### 3.4 Start and follow evaluations

For an ordinary run choose an enabled agent, available release and label. Preview effective limits and optional pricing. Starting a run does not execute the external agent or issue its API key.

For a [benchmark](benchmark.md), select the comparison axis, variants and repetitions. Show which settings must match. Preview assignments, cache conditions, budgets, inference access, measurement sources and optional common rate card. Use direct inference in the first MVP. Show compatible proxy profiles only if the [optional inference proxy](benchmark.md#3-inference-proxy) is added later. Explain rejected combinations before starting work.

On run detail show the release, agent, software and policy identities, state, assistance, score, deadline and elapsed time. Follow task progress through requests, readiness, failed attempts, replacement, solve and cleanup. Link submissions to their actor, outcome and exact measurement snapshot. Preserve history without displaying submitted answers.

Explain the consequences of completion, cancellation and operator intervention. A human completion must never invent a final collection. Disable closed actions while preserving historical inspection.

### 3.5 Control targets

Let the operator start, stop and replace eligible targets. Distinguish queued work from allocated instances. Show availability, expiry, failure and cleanup status. Give truthful retry guidance for quota, capacity and worker failures. A benchmark solve ends access.

Expose an endpoint only while authorized and ready. Handle run-scoped target tokens separately from agent keys. Explain issuer-specific rotation, expiry and how to send a token using a placeholder in a request example. Keep target content on its own domain. Never embed it or put credentials in the URL.

### 3.6 Submit a flag

Limit selection to eligible tasks in the active run. Before submission explain that **any recorded operator attempt marks the run assisted**, even a wrong answer. Conceal input and omit synthetic telemetry. Preserve only the in-memory data needed for an explicit retry of the same attempt. Clear it on confirmation or expiry. Show the outcome and points, then refresh assistance and standings.

## 4. Results

### 4.1 Scoreboard

Choose one release. Group runs by assignment, effective limits and brief access. Default to finalized, unassisted runs. Preserve [server ranks and ties](platform-backend.md#53-ranking-and-comparison), separate provisional results and label filters that change the cohort. Show agent, score, state, elapsed time, input and output tokens and cache hit rate. Keep links to run evidence. Refresh inconsistent results as a unit.

### 4.2 Measurement detail

Prioritize raw counts and durations. Show source, coverage, adapter version, model breakdown and snapshot history. Distinguish measured zero, missing data and a cache rate that is undefined because no input was consumed. Explain when tool or inference durations overlap. Use [server calculations](platform-backend.md#8-measurements).

Let authorized operators inspect a task’s [activity](agent-harness.md#tool-and-http-activity) at a selected snapshot. Show parallel tools, their child requests, retries, timings, outcomes and byte counts where known. Distinguish summed tool time from time with a tool active. Show gateway observations separately with their own cutoff. Explain gaps and deviations. Let authorized operators export the scoped evidence needed to [reproduce the result](benchmark.md#reproducing-a-result). Keep private holdout material and raw payloads out of this view.

For direct runs show reported usage. For metered runs show proxy coverage and pending work separately from runner measurements. Include task and shared usage only where attribution is supported. Preserve unpriced measurements. With pricing enabled show the estimated total, applied rates, revision and source or the reason it is unavailable.

### 4.3 Compare runs and trials

Support side-by-side inspection of runs on one release. Highlight differences in actual software, access, resource limits and cache policy. Pair time to solve with unsolved counts and cache hit rate with absolute uncached tokens per solve. Expose missing trials, incomplete evidence, drift and assistance in the [full benchmark report](benchmark.md#4-report-all-trials). Distinguish raw awards from autonomous solves. Keep all planned assignments visible when an operator intervenes.

Compare estimated prices only under one common rate revision. Explain API-equivalent estimates for subscriptions. When refresh or recalculation is available, show stale sources and distinguish recalculated amounts from original estimates. Prices leave ranking and coverage unchanged.

## 5. Audit, operations and verification

### 5.1 Audit and operations

Allow operators to find actions by actor, object, event and time. Show safe summaries and relevant records. Display service availability, worker liveness, effective capacity and pending cleanup independently of run results. The operator interface grants no runtime shell, filesystem or raw log access.

### 5.2 UI acceptance criteria

Use type and boundary tests, browser integration checks, keyboard and screen-reader testing. Apply optional checks when those capabilities ship.

| ID             | Observable result                                                                                                                                                              |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| UI-TYPE-01     | Reject an invalid ready endpoint. A queued request cannot reach the action for copying a ready URL.                                                                            |
| UI-SESSION-01  | MFA gates data. CSRF stays on the control origin. Logout, expiry or an account change clears access. Late responses cannot reveal secrets or restore controls.                 |
| UI-SESSION-02  | Restore valid deep links after login and refuse external redirects.                                                                                                            |
| UI-KEY-01      | Reveal a manually issued key once. Reopening its record shows only safe metadata.                                                                                              |
| UI-KEY-02      | Explain rotation and disablement. A lost issuance response never silently creates another key.                                                                                 |
| UI-CATALOG-01  | Publish updated content while an existing run retains its exact original release.                                                                                              |
| UI-CATALOG-02  | Explain invalid profiles, missing provenance and edit conflicts without overwriting newer drafts.                                                                              |
| UI-RUN-01      | A lost create response followed by retry leads to one run and one server deadline.                                                                                             |
| UI-RUN-02      | Completion, cancellation and expiry close actions while outstanding cleanup remains visible.                                                                                   |
| UI-TARGET-01   | Distinguish queue, provisioning, readiness, cleanup and terminal outcomes. Prevent solved benchmark restarts.                                                                  |
| UI-TARGET-02   | Show truthful capacity and recovery guidance through worker and cleanup failures.                                                                                              |
| UI-TARGET-03   | Issue and rotate scoped access. Request examples use placeholders. Targets receive no control-plane credentials.                                                               |
| UI-FLAG-01     | Correct, incorrect and already-solved attempts show points and assistance without retaining answers.                                                                           |
| UI-FLAG-02     | Recover a lost response safely and clear pending secrets when authorization ends.                                                                                              |
| UI-SCORE-01    | Respect release boundaries, cohort ranks, ties and provisional or cancelled status.                                                                                            |
| UI-METRIC-01   | Distinguish zero, unknown, unavailable and small nonzero values without changing rank.                                                                                         |
| UI-METRIC-02   | Late reads cannot replace newer totals. Historical attempts show the correct snapshot.                                                                                         |
| UI-METRIC-03   | Inspect an overlapping tool and fetch sequence. Show missing outcomes and coverage gaps. Keep client requests distinct from gateway counts and preserve earlier views.         |
| UI-COMPARE-01  | Disclose differences, reject mixed releases and keep historical estimates distinct from any recalculation.                                                                     |
| UI-BENCH-01    | Exercise all comparison axes without a proxy. Preserve failed or missing trials through retries.                                                                               |
| UI-BENCH-02    | Show native, custom and missing measurements accurately. Distinguish optional proxy settlement and rate provenance.                                                            |
| UI-ERROR-01    | Handle denied, invalid, conflicting, throttled and unavailable operations without claiming success.                                                                            |
| UI-A11Y-01     | Complete sign-in, key creation, target access and submission by keyboard and screen reader.                                                                                    |
| UI-A11Y-02     | Keep essential results and controls accessible at narrow widths with long labels and without color cues.                                                                       |
| UI-SECURITY-01 | Untrusted names render safely. Dismissed secrets leave no visible or persistent copy.                                                                                          |
| UI-POLL-01     | Hide, navigate, lose connectivity and return. Refresh remains bounded and resumes without stale overwrites.                                                                    |
| UI-ASTRO-01    | An authenticated operator can open a run and navigate to its scoreboard with scripts disabled. Live updates enhance the same page without losing focus or duplicating actions. |

### 5.3 End-to-end release path

Use the [shared evaluation and failure scenarios](test-plan.md#2-integration-through-real-use-cases) for the operator workflow. Inspect results through the operator app after a fresh login. Repeat the comparison workflow with and without optional services as they become available.
