# Cyber range test plan

For each public behavior, identify a concrete failure a caller could observe. Give that failure one primary test at the lowest level that can reproduce it. Add a broader test only when the interaction introduces a distinct risk.

The [backend](platform-backend.md#10-backend-acceptance-criteria), [operator app](platform-ui.md#52-ui-acceptance-criteria), [runner](agent-harness.md#acceptance), [benchmark](benchmark.md#5-acceptance) and [pack](challenge-pack-implementation-plan.md#62-acceptance-matrix) define the acceptance criteria. One scenario can satisfy several IDs. Reference them in the relevant test or suite. Avoid a second checklist that must change with every edit.

## 1. Public behavior in Rust and TypeScript

Exercise public functions, UI controls, HTTP requests or the runner’s documented interface. Keep helpers private. If PostgreSQL owns a rule, cover its variations in the database suite and use one API case to check that the caller receives the right outcome. Name each test for the behavior a caller depends on.

### Rust

- **Time and scoring.** Use fixed instants for the [clock example](benchmark.md#2-task-clocks-and-attribution). Expect one minute of provisioning, five to solve and seven from run start despite replacement. Work is eligible immediately before the deadline and closed at or after it. An absent readiness time yields no solve interval. Verify enforcement under contention in the database scenario below.
- **Usage and reports.** Feed public validation and reporting functions empty, zero, partial and complete measurements. Exercise the largest supported counts, overflow, reads plus writes above input, reasoning above output and contradictory complete breakdowns. Reproduce the [weighted cache example](benchmark.md#4-report-all-trials). With zero solves, the per-solve ratio is unavailable. When pricing ships, use the [worked price](platform-backend.md#85-token-pricing) and remove a required rate. Scores and counts must survive.
- **HTTP behavior.** Send requests through the configured Axum router with its normal middleware. Cover invalid, oversized and conflicting input, a denied request and a successful retry after overload. Assert the documented status, safe error category, retry guidance where applicable and subsequent service availability. Check actual success and error responses against generated OpenAPI in these tests. Use a live connection for streaming and disconnects.

### TypeScript contracts

From each TypeScript workspace run `vp check --deny-warnings`, the pinned compiler through `vp exec tsc --noEmit` and `vp test`. Include the operator app’s Astro template check. Use the [publisher’s compile-time fixtures](../../../packages/publisher/src/domain/identifiers.compile.ts) as the pattern. Pair a legal call with a single targeted, explained `@ts-expect-error` in a test. If the invalid call becomes legal, the fixture must fail CI.

Exercise the [runner’s public types](agent-harness.md#implementation-and-type-safety) where a future change could silently weaken a guarantee. Try a trial ID in place of a run ID, a queued target where a ready one is required, an answer on an unsolved result and a partial count where a complete total is required. Check that handlers cover every variant. Keep these tests independent of the internal representation.

Test runtime facts at the point of use. Reject malformed or unknown variants in the closed range telemetry contract, out-of-range counts and contradictory records without advancing the accepted sequence. Revoke a previously valid credential between validation and use in the [authorization scenarios](#authorization-and-confidentiality).

### TypeScript operator app

- **Operator app.** Exercise the exported client boundary with a valid response, a malformed ready endpoint and a counter the chosen representation cannot preserve exactly. Reject unsafe actions and silent rounding. Show queued versus ready, stale versus current, and unknown versus measured zero through the controls and text an operator sees. Use server scores and percentages as supplied.
- **Browser behavior.** Use accessible names and roles. Delay a key reveal until after logout or an account switch. Complete an old refresh after a newer one. Neither may restore a secret, action or obsolete total. Check an untrusted label renders as text. Use the same operator journey for keyboard, focus, narrow-screen and screen-reader checks.
- **Native Astro.** With a verified session and scripts disabled, open a run by URL and follow its scoreboard link. Check that the [initial HTML](platform-ui.md#12-native-astro) contains authorized results. Request the same URL with a different, unauthorized session and verify no protected content is returned. Enable scripts and check that refreshes preserve focus and never repeat a submission.

### TypeScript runner and custom harness

Exercise the same [ACP v2](agent-harness.md#agent-client-protocol-v2) session through the custom harness and a bridged CLI fixture. Reject a v1 response or missing required capability before sending a brief. Accept a prompt, delay completion and interrupt the connection. Resume with repeated tool updates. Observe one execution, one measurement and one submission. An unrecognized optional field must never unlock a permission. An acknowledgement or idle state alone cannot earn a solve.

Replay sanitized, versioned native exports through the adapters. Run a small custom process through the supported result and usage channels. Repeated cumulative totals count once, distinct retries count separately, and a truncated export leaves partial coverage. A valid answer still reaches the API without telemetry. A malformed result cannot report a solve. A marker placed in discarded content must stay out of reports and diagnostics.

Cancel a run while a disposable child is producing output and a delivery is pending. Include an agent reporting idle with a background task still running. Assert bounded shutdown, no orphaned child and no new work after closure. Recover the last committed snapshot on resume. A failed cleanup stays visible until reconciled.

### Keeping tests stable

Skip tests of private methods, generated getters, SQL text, internal call order, CSS classes and whole-page snapshots. Use small input tables when only a boundary value varies. For a regression, demonstrate that the test fails for the original defect and survives a behavior-preserving refactor.

## 2. Integration through real use cases

Use a disposable range project with real Supabase Auth, PostgreSQL, the restricted API login and normal authorization. Use a trusted harmless fixture with a known outcome. Exercise the real sandbox worker, HTTPS gateway and target whenever the result depends on them. Keep provider fixtures local. No paid inference, pricing service or inference proxy is needed for the MVP.

Start through the public HTTP API. As the operator app and runner ship, use them for the same journey. Use a real browser where session or interaction behavior matters. Use HTTP clients for concurrency and access checks. Verify durable effects by reading back as an authorized caller on a fresh connection. Use privileged inspection only for setup, cleanup and invariants the public interface cannot establish, such as absence of stored answers.

### First complete evaluation

Start with an unseeded database. Provision a range operator with catalog authority and enroll TOTP. Keep the [transactional scoring fixture](../../../supabase/tests/fixtures/setup.sql) for rollback-only SQL tests. Use the real [scoring setup](platform-backend.md#52-flag-submission-transaction) for committed API calls.

1. Sign in with password and TOTP. Publish a one-task release worth 100 points and retry after losing the response. Expect one track, release, offering and initial owner. Verify the API login has no general publisher privileges. Register workers and issue an agent key.
2. Attempt to start without a scoring key. Expect no run. Register the key twice and verify one active reference. Start a run. Drop the creation response after commit and repeat the same request. Recover one run and its original deadline.
3. Start the runner independently with no builder available. Request a target and retry after a lost response. Verify one instance serves the pinned image and use its authorized endpoint after HTTP readiness. Report a cumulative 2,000 input tokens including 500 cache reads. Submit the fixture answer. Lose the response after commit and resume the runner with the same submission identity.
4. Complete the run with the same final snapshot. Replay the submission with the still-valid agent key. The server returns the original outcome without reopening access. Revoke the key and verify the same replay is denied.
5. Reload the scoreboard in a fresh operator session. Expect one submission, one award of 100 points, 2,000 input tokens and a 25% cache hit rate. The attempt links to the original snapshot. Verify cleanup finished and capacity can be reused.

This journey covers creation and submission replay across clients (`UI-RUN-01`, `HARNESS-02`, `BE-FLAG-03`, `BE-METRIC-02`). Reuse its setup for independent cases below. Stop each test once its outcome is established.

### Authorization and confidentiality

Pair each denial with an allowed control on the same resource. Check the caller learns no private data and the intended change did not occur. Security audit events may still be recorded.

| Action                                                                                                                                                                    | Required observation                                                                                                                                                            |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Try an operator mutation before MFA, from a foreign origin or without CSRF proof. Try a protected staff read and write through the range Data API with a real Auth token. | Only the properly scoped operator session through the range API succeeds. Remove offering authority and retry a previously successful request. Access is denied even on replay. |
| Use a second agent to request the first agent’s history, target and submission results. Try to discover a private holdout or start it as an ordinary run.                 | Private records remain indistinguishable from unavailable records. The assigned runner sees only authorized work. The original owner’s state is unchanged.                      |
| Lose a key issuance response. Inspect the record, try to recover the secret and revoke the key.                                                                           | Only safe metadata remains. Recovery cannot reveal the key or silently create another one.                                                                                      |
| Revoke a live target credential during an authorized stream.                                                                                                              | New requests fail immediately and the stream ends within five seconds or by hard expiry, whichever is earlier. An unrelated authorized session still works.                     |
| Use distinct synthetic markers for application credentials, platform credentials and an answer. Inspect the disposable receiving service and diagnostic outputs.          | Only intended application credentials reach the target. No agent key, target token or answer appears in history, logs, traces or browser storage.                               |

### Integrity and recovery

| Action or fault                                                                                                                                                | Required observation                                                                                                                                                                                                          |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Publish a changed version during a run. Start a second run on the new release.                                                                                 | Each sees its own revision, image, limits and result. A stale draft cannot overwrite newer work.                                                                                                                              |
| Race two runners using the same assigned key for one trial. Stop the winner, resume from its checkpoint and try the stale runner again.                        | Only one harness starts initially. The new owner continues the same run and sequence. Stale writes and target access fail. If shutdown is uncertain, no replacement dispatches work.                                          |
| Submit two independently identified correct answers concurrently. Separately, change the answer under a previously accepted request identity.                  | One award across both attempts. The other match reports already solved. Changed replay conflicts without modifying history.                                                                                                   |
| Force failure after scoring but before commit, then recover and repeat the original request.                                                                   | No partial submission, award, snapshot link, assistance or success audit survives rollback. Retry produces one committed result.                                                                                              |
| Hold a submission behind a database lock until the server deadline passes. Release it before the expiry job runs. Race completion and cancellation separately. | No late verdict, measurement or award. One terminal outcome, access revoked and cleanup requested durably. A delayed expiry job cannot extend recorded duration.                                                              |
| Exhaust the failed-answer budget. Try one correct and one incorrect new answer and replay an earlier accepted attempt.                                         | New attempts are equally throttled without adding history. Authorized replay retrieves the original result.                                                                                                                   |
| On a one-task trial, submit an invalid operator request, then a wrong answer and finally the correct answer.                                                   | The malformed request has no effect. The wrong answer marks assistance. Preserve the 100-point award in assisted history. Show zero autonomous solves out of one planned assignment, no default rank and no efficiency ratio. |
| Report cumulative input of 100, missing, 90 and 120. Lose the final export in a second run.                                                                    | Reject 90 across the gap. A complete final report yields 120. The interrupted run retains its solve and known subtotal with no unsupported efficiency total.                                                                  |
| Start a parent and child session. Restart the runner and deliver only the complete parent export.                                                              | Keep the parent subtotal and the server score. Report the missing child and withhold affected totals even though every received stream ended cleanly.                                                                         |

### Reproduce a custom harness run

Exercise the [custom harness](agent-harness.md#tool-and-http-activity) against a harmless local target through the real gateway. Use this same scenario for `HARNESS-11`, `BE-METRIC-08`, `UI-METRIC-03` and `BENCH-09`.

1. Run a fetch tool and a file tool concurrently. Let the fetch follow one redirect to the same target, fail the next dispatch locally before it reaches the gateway and retry successfully. Verify the fixture received two application requests, excluding readiness probes. Expect **two tool calls, three client HTTP attempts and two gateway admissions**. Only the fetch owns those attempts. Verify method, redirect and final status, the missing status on local failure and known byte counts using fixed, uncompressed bodies.
2. Save a snapshot while work is in flight. Deliver the terminal records and retry the same upload. A fresh operator view must show the original counts once. The earlier snapshot still shows unfinished work. In a separate interrupted run, close during a request. Preserve its admission and leave the incomplete outcome unknown.
3. Export the evidence with an authorized account. Deny an unrelated account. Rebuild the closed report offline with the recorded versions, then verify a changed input fails the integrity check. Compare all numeric results, omissions, coverage and ordering with the original. Verify that no action runs again. Check that synthetic markers from URLs, headers, arguments and errors never reach stored events, exports, reports or diagnostics.
4. Repeat with an unobserved subprocess path. Mark HTTP coverage partial and withhold that efficiency comparison. Keep the score, platform observations and independently complete metrics. Change one pinned tool revision and confirm the mismatch is disclosed.

Use fixed intervals in the public calculation test. A fetch active from 0 to 80 ms and a file tool from 40 to 100 ms yield **140 ms summed, 100 ms active and a peak of two**. Adjacent intervals never overlap. In the live test coordinate overlap explicitly and compare against recorded times instead of expecting exact execution speed.

### Compare direct trials

Use the same fixture model with two harnesses. Give both one solve on identical tasks, one with complete counters and one with an interrupted export. Reload the report. Scores tie, server timing remains visible and the incomplete measurements cannot support an efficiency winner. With the harness fixed across models, record an unexpected model switch. The trial stays visible and loses single-model attribution.

For one variant, plan two repetitions of two tasks. Solve one task in the first repetition and leave the other repetition unstarted. Show one solve out of four planned assignments. Leave the missing trial’s usage and timing unknown. Withhold a controlled comparison.

Compare runs on the same release. Vary one condition at a time across pairs of runs. Check task selection, effective limits and access to the brief before readiness. Each change separates the rankings. Runs with identical conditions still share a scoreboard.

### Worker and gateway failures

On the actual disposable runtime, let a target accept TCP while failing HTTP readiness. Verify no endpoint is granted. Interrupt cleanup and restart the worker. Capacity stays reserved until cleanup is confirmed. Replace a previously ready target and verify its old endpoint stays closed, the first readiness time survives and the original answer can still earn only one award.

Run the [gateway and containment checks](platform-backend.md#https-gateway-and-containment) against the deployed profile with controlled test destinations. Verify both the intended service path and isolation from other targets and infrastructure. Interrupt database access during a run. New access must fail closed, existing deadlines must hold and recovery must reconcile outstanding work. Verify normal service with the next authorized request.

## 3. Reliable execution

- Coordinate races with independent connections, explicit readiness signals and bounded waits. Reuse the two-connection pattern in the [concurrency harness](../../../supabase/tests/task_concurrency.mjs) where appropriate. Avoid fixed sleeps. Simulate a lost response at the transport boundary and verify the commit independently. Keep fault injection out of production endpoints.
- Use isolated identities and clean up even on failure. Follow the [database test toolkit](../../../supabase/tests/README.md) for rollback-based SQL tests. Multi-connection and worker flows need committed fixtures in an isolated environment. Reuse the existing grant, RPC and policy suites, distinguishing range restrictions from teaching permissions.
- Run affected Rust tests in `nix develop` and the [existing Nix checks](../../../.github/workflows/rust.yml) in CI. Regenerate OpenAPI and its TypeScript client, check drift and run the [TypeScript checks](#typescript-contracts) for both the runner and operator app. For shared schema changes run [both database suites and the learner workflow](README.md#shared-core-and-learner-compatibility). Run concurrency cases separately. The existing `vp run supabase:test:concurrency` covers core races. Add range-specific interleavings against a disposable range database.
- Before shipping each capability, exercise its real use cases and failure paths. Require the full [pack acceptance matrix](challenge-pack-implementation-plan.md#62-acceptance-matrix) for a pack release. Run restore checks in isolation. Gate optional pricing and proxy tests on those features shipping. A skipped integration test provides no evidence of a pass.
