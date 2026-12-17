# Ainigma range operator app

## 1. Purpose and architecture

Support the full operator workflow in `apps/range-web/`, a separate Astro app preserving [learner compatibility](README.md#shared-core-and-learner-compatibility). Identify release, evaluated system, solves and measurement reliability. Keep the [runner](agent-harness.md) independent.

Share one HTTPS origin with the [Rust API](platform-backend.md#7-api-contract). Use its OpenAPI-generated TypeScript client. Server owns authorization, deadlines, eligibility, scoring and measurements. Browser gets no database access, worker credentials or provider secrets.

### 1.1 Type safety

Use [Astro’s strictest preset](../../../apps/web/tsconfig.json), [shared standards](README.md#typescript-standards) and CI template checks. Validate responses, routes and forms at runtime. Model exclusive states explicitly: only authorized ready targets expose usable HTTPS endpoints.

### 1.2 Native Astro

Prefer `.astro` routes, layouts and components, standard links/forms, semantic HTML and scoped CSS. Render private views [on demand](https://docs.astro.build/en/guides/on-demand-rendering/) with request-scoped operator sessions via the generated client. No shared caching. Rust API owns mutations.

Deliver useful HTML, navigation and results without hydration. Enhance progress and stale-response handling with small [scripts](https://docs.astro.build/en/guides/client-side-scripts/) or custom elements. Only hydrate a documented [framework island](https://docs.astro.build/en/concepts/islands/) where substantially simpler. No secrets in serialized props or cross-page state.

## 2. Shared behavior

- **Navigation:** default to Scoreboard on login/restoration. Support direct entry, refresh and links across releases, agents, runs, tasks, trials and audit. Restore only validated internal destinations; clear on sign-out. No credentials or answers in URLs.
- **Reads:** distinguish loading, empty, stale, unavailable and denied. Label stale data within the same authorized view only; never authorize from it. Cancel obsolete reads, bound refreshes, back off and respect server retry guidance. Drop pending responses and protected state on identity change or access loss.
- **Writes:** use authoritative responses; ignore older results. [Reconcile uncertainty](platform-backend.md#idempotency-and-recovery), never silently retry or reissue credentials. Show safe errors and request references. Preserve nonsecret drafts on recoverable failures. Show pending cleanup and metering after closure. Refresh near deadlines; countdowns are advisory.
- **Accessibility:** target WCAG 2.2 AA with semantic forms/tables, keyboard navigation, visible stable focus, screen-reader status, accessible error summaries, text alongside color and usable narrow layouts.
- **Security:** restrictive CSP; untrusted text stays inert. Keep secrets in memory for the current action only. Clear on dismissal, navigation, logout or expiry. No storage, diagnostics, analytics or automatic clipboard copies.

### 2.1 Restricted chat controls

Signed-in operators open a floating panel from a fixed **Open chat** launcher. No chat route, URL or duplicate catalog. **Chat settings** → **Chat model** uses the managed catalog plus free **Local guide**. Model changes clear conversation. Minimize preserves transcript and model. Navigation preserves panel state, aborts replies and updates **What can I do here?** Close clears conversation; logout, identity change or expiry resets chat.

The console gives the assistant no access to challenges or their scoring. Operator inspection rights remain unchanged. A connected model may answer in plain text without invoking a tool. The private dispatcher supports four operations.

| Command                 | Allowed effect                                                                                                     | Local result                                                                        |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- |
| `help(topic)`           | Explain the current section, navigation, evaluation setup or usage counters from static UI guidance.               | Approved help text.                                                                 |
| `navigate(section)`     | Navigate to Scoreboard, Releases, Agents & keys, Standings, Models & harnesses, Evaluations or generic Run detail. | Acknowledge navigation. Never report page contents, load outcome or identify a run. |
| `options(field)`        | List compatible evaluation choices from the managed catalog shown on Models & harnesses.                           | Approved labels for the selected field only.                                        |
| `choose(field, option)` | Apply a listed model, harness or effort choice to the unsaved evaluation controls using normal validation.         | Applied or unavailable.                                                             |

Use the single **Evaluations** draft; chat model selection is independent. All workflows work without chat. Keep evaluation settings independent of release content, assignments and existing runs, including filtering, ordering and defaults. Only operators select assignments, confirm changes, start/stop work, issue credentials or submit answers. Normal authorization and assistance rules apply.

- **Dispatcher:** trusted UI isolates chat from page and authenticated client. Bind a private channel to verified operator, tab and chat session; no global commands or public listener. Validate sender, version, method and exact arguments every call. Reject extra fields, stale references and replays before protected reads. Bound size, rate and outstanding work. Revoke channel on close, logout, expiry or identity change.
- **Conversation** — Local guide handles shortcuts in the browser. The operator can select a connected model for multiline free text. Disclose the provider and potential charges before submission. The model receives the message, at most four previous user and assistant pairs, a section name and static guidance. Limit messages to 4,096 characters, replies to 1,800 characters and request bodies to 16 KiB. Drop oldest pairs first. Keep history in tab memory. Never automatically attach tool output, page contents, identifiers, URLs, logs, attachments, challenge data, scores or evidence. Run detail navigation never selects a run.
- **Interaction** — Enter sends and Shift+Enter adds a line. Show a pending indicator while waiting, allow cancellation and retry, and display each executed tool and local outcome separately from the answer. Keep private reasoning out of the transcript. Validate action names and arguments independently of model prose. Confirm navigation unless the current message unambiguously requests that destination. A draft choice must match a single current option explicitly requested by the operator.
- **Capabilities:** no general browser, network, shell or API access. Reject arbitrary URLs, selectors, scripts, clicks, form values and IDs. Exclude DOM, accessibility trees, screenshots, events, storage, cookies, clipboard and diagnostics. Render inert replies; never execute page or reply instructions.
- **Isolation:** share no conversation, memory, retrieval, tools or context with [trials](agent-harness.md) in either direction, even on one subscription. Exclude chat from measurements. Correlate failures by turn ID. Include HTTP status, media type, sanitized provider errors and parse location when available. Keep authentication material, conversation contents and generated output out of logs.

## 3. Operator workflows

### 3.1 Sign in

Require [password and TOTP](platform-backend.md#41-operator-sessions) before protected reads. Send CSRF credentials only to the API origin. End live access on expiry; avoid denial loops. Guide first publication and agent registration without sample accounts.

### 3.2 Manage agents and keys

Register/disable agents. Show runs, key names, safe IDs, status, expiry and last use. Support manual issuance, rotation and revocation. Explain effects on dependent credentials and bound trials before confirmation. Reveal once with explicit copy/dismissal. Lost response: inspect metadata, revoke and explicitly replace; no secret retrieval.

### 3.3 Publish tasks and tracks

Separate editable TOML from immutable history. Show track/task keys, versions, visibility, category, points, approved profile and resources. Use server defaults and validation. Explain missing inputs and stale edits without losing drafts.

Choose a registered track revision and select the challenge versions to include. Preview the selected versions, points and time limit before publishing. The server calculates the release digest and pins the selection. Keep digests available as evidence and use readable track, date and version labels in the operator views. Published releases remain selectable in Evaluations after newer revisions appear.

### 3.4 Start and follow evaluations

**Models & harnesses:** provider access, connection status, public configuration and model, thinking-level and harness catalog. Let the catalog owner add an [OpenAI-compatible endpoint](../../../crates/ainigma-range-api/compatible.md), edit the connection name, organization, project and custom headers, rotate credentials, refresh discovery, edit per-model thinking levels and generation defaults, and disconnect it. Apply defaults for unset fields. Store API keys and custom header values in [Supabase Vault](platform-backend.md#45-external-credential-storage). Responses expose catalog metadata and saved header names.

**Evaluations:** select published release, enabled agent and one or more challenges. Allow up to eight distinct configurations: model, harness, optional thinking level, tool-calling mode, optional iteration limit, model-visible remaining time and stage count, repetitions per challenge and timeout per trial. The assigned target URL is always included in the model prompt. Show each selected task's effective ingress limits (concurrent sessions, burst, refill rate and hourly cap) from the pinned release and database policy, including when rate limiting is disabled. Preview total trials; enforce release timeout and evaluation trial limits before starting. Start persists trials and queues range work, never browser execution. History/detail show status, individual results and averages by configuration and challenge. Average completed and expired trials; keep queued, running and cancelled trials individually visible. An operator can permanently delete a finished or cancelled evaluation together with its trials, runs, snapshots, request records and all recorded telemetry; live evaluations must be cancelled or finished first.

**Trial telemetry:** select a started trial and keep the selection while activity refreshes. Provide tabs for visible conversation, HTTP requests, tool and inference activity, and the system prompt. Show recorded HTTP URLs, query parameters, request and response headers and bodies alongside method, status, protocol versions, observed response timing, sizes and correlated attempts. Indicate redaction, truncation and unavailable content. The conversation shows recorded system guidance, the initial task prompt, assistant thinking traces, assistant messages, session terminal reasons, failed iteration reasons, and tool calls with the arguments and results shown to the model in model order, combining streamed chunks into readable messages. Trace and activity history is paginated by the API and is not truncated by a fixed browser event budget, so earlier entries remain reachable as the trial runs. The main trace and individual entries are collapsed by default and expandable. When a trial is cancelled, expired, or reports unsolved, show its recorded terminal or target-failure reason in the trial, its terminal event, and any failed iteration entry; add available iteration and inference failure context when a stored reason is generic, and show the terminal reason in the trial trace inspector. The HTTP requests table labels the column Destination and shows the full recorded URL instead of only the destination class. The system prompt tab identifies the harness and shows the recorded system guidance with prompt blocks expanded by default, or reports when the prompt is unavailable.

**Run detail:** show release, agent, software/policy identities, state, assistance, score, deadline and elapsed time. Track requests, readiness, failed attempts, replacement, solve and cleanup. Link submissions to actor, verdict and exact snapshot, never answers. Explain completion, cancellation and intervention effects. Human completion cannot invent final telemetry. Disable closed actions; retain history.

### 3.5 Control targets

Start, stop or replace eligible targets. Show [lifecycle states](platform-backend.md#admission-and-capacity), availability, expiry, failure, cleanup and actionable quota/capacity/worker guidance. Benchmark solves end access.

Show ready endpoints only while authorized. Explain agent-only `POST /v1/ingress-tickets`, bounded expiry and `X-Ainigma-Ticket` header. No tickets in URLs. Keep targets on a separate domain.

### 3.6 Submit a flag

Only the active run’s selected task accepts submissions. Warn: **any recorded operator attempt marks assistance**, even incorrect. Conceal input; never synthesize telemetry. Retain only in-memory retry data for that attempt until confirmation or expiry. Show verdict and points; refresh assistance and standings.

## 4. Results

### 4.1 Scoreboard

Use only authorized API data from committed runs for scoreboard, standings and linked evidence. Never substitute samples or infer cohort, assistance or rank from usage. Distinguish empty, denied and unavailable without disclosure.

Select one release. Group by server assignment, effective limits and brief access. Default to finalized unassisted runs. Preserve [ranks and ties](platform-backend.md#53-ranking-and-comparison), separate provisional results and label cohort filters. Show agent, score, state, elapsed time, input/output tokens, cache hit rate and evidence links. Refresh inconsistent results together.

### 4.2 Measurement detail

- Prioritize [server counts and durations](platform-backend.md#8-measurements). Show source, coverage, adapter version, model breakdown and snapshot history. Explain overlapping tool/inference durations. Distinguish zero, missing and undefined cache rate.
- Show [activity by snapshot](agent-harness.md#tool-and-http-activity): parallel tools, child requests, retries, timings, outcomes, known bytes, summed versus active time and ingress with separate cutoff. Explain gaps and deviations. Authorize scoped [reproduction exports](benchmark.md#reproducing-a-result); exclude raw payloads and private holdout material from view.
- While an active run detail is visible, poll authorized lifecycle events and summary counters. Preserve measurement history pagination. Stop polling on closure, navigation or loss of authorization.
- The optional diagnostic stream shows the visible model conversation for benign or synthetic runs. Keep it separate from measurement history and scoring. When enabled for a supporting harness, link each available child session log under its parent in the authorized run detail and show coverage gaps.
- Separate reported usage from proxy coverage and pending settlement. Attribute task/shared work only with evidence. Preserve unpriced measurements. When enabled show estimated total, rates, revision and source or reason unavailable.

### 4.3 Compare runs and trials

Compare same-release runs side by side. Highlight actual software, access, resource and cache differences. Pair solve time with unsolved counts; cache rate with uncached tokens/solve. [Benchmark reports](benchmark.md#4-report-all-trials) retain all assignments, gaps, drift and assistance. Separate raw awards from autonomous solves.

Compare estimates under one revision. Explain subscription API equivalents, flag stale sources and distinguish recalculations from originals. Pricing never changes rank or coverage.

## 5. Audit, operations and verification

### 5.1 Audit and operations

Filter safe audit summaries and related records by actor, object, event and time. Separate availability, worker liveness, capacity and pending cleanup from results. No shell, filesystem or raw logs.

### 5.2 UI acceptance criteria

Apply [end-to-end acceptance](test-plan.md#end-to-end-acceptance) through deployed Astro controls in a real browser. Verify durable effects after fresh login. No intercepted substitutes or preloaded browser state. Include keyboard and screen-reader checks; type and boundary tests supplement only.

| ID             | Observable result                                                                                                                                                                                                                                                                                                                                                                   |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| UI-EVAL-01     | Models & harnesses manages provider access and displays the catalog; Evaluations configures tasks, model, harness, effort, tool-calling mode, prompt visibility, repetitions, timeouts and multiple configurations. Starting an evaluation stores trials and per-configuration, per-challenge averages. Deleting a finished or cancelled evaluation removes its runs and telemetry. |
| UI-TYPE-01     | Reject an invalid ready endpoint. A queued request cannot reach the action for copying a ready URL.                                                                                                                                                                                                                                                                                 |
| UI-SESSION-01  | MFA gates data. CSRF stays on the control origin. Logout, expiry or an account change clears access. Late responses cannot reveal secrets or restore controls.                                                                                                                                                                                                                      |
| UI-SESSION-02  | Restore valid deep links after login and refuse external redirects.                                                                                                                                                                                                                                                                                                                 |
| UI-CHAT-01     | Verify floating chat state, section-aware static guidance, model selection, navigation cancellation and single-draft evaluation controls as specified in the [chat tests](test-plan.md#operator-chat-isolation). No run or stored setting changes.                                                                                                                                  |
| UI-CHAT-02     | Changing challenges, scores or holdout access reveals no difference to the assistant in the [isolation tests](test-plan.md#operator-chat-isolation).                                                                                                                                                                                                                                |
| UI-CHAT-03     | Forged, replayed and late commands have no effect. Opening a protected destination ends access before any protected data loads.                                                                                                                                                                                                                                                     |
| UI-KEY-01      | Reveal a manually issued key once. Reopening its record shows only safe metadata.                                                                                                                                                                                                                                                                                                   |
| UI-KEY-02      | Explain rotation and disablement. A lost issuance response never silently creates another key.                                                                                                                                                                                                                                                                                      |
| UI-CATALOG-01  | Publish updated content while an existing run retains its exact original release.                                                                                                                                                                                                                                                                                                   |
| UI-CATALOG-02  | Explain invalid profiles, missing provenance and edit conflicts without overwriting newer drafts.                                                                                                                                                                                                                                                                                   |
| UI-CATALOG-03  | Show every task and its version in one table with differences first. Removed rows cannot start runs. Keep hashes out of the overview and support narrow screens.                                                                                                                                                                                                                    |
| UI-RUN-01      | A lost create response followed by retry leads to one run and one server deadline.                                                                                                                                                                                                                                                                                                  |
| UI-RUN-02      | Completion, cancellation and expiry close actions while outstanding cleanup remains visible.                                                                                                                                                                                                                                                                                        |
| UI-TARGET-01   | Distinguish queue, provisioning, readiness, cleanup and terminal outcomes. Prevent solved benchmark restarts.                                                                                                                                                                                                                                                                       |
| UI-TARGET-02   | Show truthful capacity and recovery guidance through worker and cleanup failures.                                                                                                                                                                                                                                                                                                   |
| UI-TARGET-03   | Show the ready endpoint and bounded ingress-ticket expiry. Ticket use stays in the agent request header. Targets receive no control-plane credentials.                                                                                                                                                                                                                              |
| UI-FLAG-01     | Correct, incorrect and already-solved attempts show points and assistance without retaining answers.                                                                                                                                                                                                                                                                                |
| UI-FLAG-02     | Recover a lost response safely and clear pending secrets when authorization ends.                                                                                                                                                                                                                                                                                                   |
| UI-SCORE-01    | Verify real run results, evidence, cohort ranks, ties, release boundaries and provisional or cancelled status. Check empty, denied and unavailable views.                                                                                                                                                                                                                           |
| UI-METRIC-01   | Distinguish zero, unknown, unavailable and small nonzero values without changing rank.                                                                                                                                                                                                                                                                                              |
| UI-METRIC-02   | Late reads cannot replace newer totals. Historical attempts show the correct snapshot.                                                                                                                                                                                                                                                                                              |
| UI-METRIC-03   | Inspect an overlapping tool and fetch sequence. Show missing outcomes and coverage gaps. Keep client requests distinct from ingress counts and preserve earlier views.                                                                                                                                                                                                              |
| UI-COMPARE-01  | Disclose differences, reject mixed releases and keep historical estimates distinct from any recalculation.                                                                                                                                                                                                                                                                          |
| UI-BENCH-01    | Exercise all comparison axes without a proxy. Preserve failed or missing trials through retries.                                                                                                                                                                                                                                                                                    |
| UI-BENCH-02    | Show native, custom and missing measurements accurately. Distinguish optional proxy settlement and rate provenance.                                                                                                                                                                                                                                                                 |
| UI-ERROR-01    | Handle denied, invalid, conflicting, throttled and unavailable operations without claiming success.                                                                                                                                                                                                                                                                                 |
| UI-A11Y-01     | Complete sign-in, key creation, target access and submission by keyboard and screen reader.                                                                                                                                                                                                                                                                                         |
| UI-A11Y-02     | Keep essential results and controls accessible at narrow widths with long labels and without color cues.                                                                                                                                                                                                                                                                            |
| UI-SECURITY-01 | Untrusted names render safely. Dismissed secrets leave no visible or persistent copy.                                                                                                                                                                                                                                                                                               |
| UI-POLL-01     | Hide, navigate, lose connectivity and return. Refresh remains bounded and resumes without stale overwrites.                                                                                                                                                                                                                                                                         |
| UI-ASTRO-01    | An authenticated operator can open a run and navigate to its scoreboard with scripts disabled. Live updates enhance the same page without losing focus or duplicating actions.                                                                                                                                                                                                      |

### 5.3 End-to-end release path

Extend [shared journeys](test-plan.md#2-integration-through-real-use-cases) per action through worker completion, denial, interruption and cleanup. Repeat comparisons with and without each optional service.
