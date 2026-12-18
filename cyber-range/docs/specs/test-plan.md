# Cyber range test plan

## End-to-end acceptance

**Each increment must deliver a working production behavior end to end.** Extend the smallest useful journey across affected systems together. Existing and new cases must pass. Blocked or skipped means unverified, not complete.

- **Only [test-only challenges](../../tests/challenges/).** Keep independent cases under `cyber-range/tests/challenges/`. Never depend on real public, private or holdout challenges, sources, images, solutions, IDs or inventories. Add minimal challenges using normal TOML, inputs, build and runtime contracts. Never special-case them in production.
- **Production path.** Deploy actual services and workers in isolation using documented entrypoints, configuration files and credentials. Drive intended UI, CLI or network endpoints with normal authentication and permissions. Never substitute mocks, stubs, in-process handlers, alternate test modes or hard-coded responses.
- **Durable state.** Real operations commit PostgreSQL state; workers claim and execute work. Verify visible outcomes, durable effects, unchanged unrelated state and cleanup through fresh authorized clients. Never seed results, edit state, invoke private helpers or impersonate workers to manufacture success.
- **Functional contracts.** Test success, boundaries, denial, invalid input and applicable retries, concurrency, interruption and recovery. Refactoring internals must preserve tests. Focused checks supplement, never replace, end-to-end proof.

Reference [backend](platform-backend.md#10-backend-acceptance-criteria), [UI](platform-ui.md#52-ui-acceptance-criteria), [runner](agent-harness.md#acceptance) and [benchmark](benchmark.md#5-acceptance) IDs in tests. One scenario may cover several; avoid duplicate checklists.

## 1. Public behavior in Rust and TypeScript

Name tests for caller-visible behavior. Exercise rules and edge cases through public interfaces, including PostgreSQL-enforced rules. Supplement with database invariants, calculation examples and compile-time checks.

### Rust

- **Clocks:** reproduce the [replacement example](benchmark.md#2-task-clocks-and-attribution): 1 minute provisioning, 5 to solve, 7 elapsed. No readiness means no solve interval. Verify eligibility immediately before, never at/after deadline, including contention.
- **Reports:** test empty, zero, partial, complete, maximum and overflowing counts; reject impossible cache/reasoning subsets and inconsistent complete totals. Reproduce [weighted cache](benchmark.md#4-report-all-trials); zero solves yield no ratio. For pricing, reproduce the [worked example](platform-backend.md#85-token-pricing), then remove a required rate. Preserve scores and counts.
- **HTTP:** send invalid, oversized, conflicting and unauthorized requests through deployed middleware. Retry after overload. Check success/error responses against OpenAPI, status, safe category, retry guidance and continued availability. Exercise streaming and disconnects.

### TypeScript contracts

Per workspace run `vp check --deny-warnings`, pinned `vp exec tsc --noEmit` and `vp test`; check Astro templates. Pair legal calls with targeted, explained `@ts-expect-error` [fixtures](../../../packages/publisher/src/domain/identifiers.compile.ts) that fail CI if invalid calls become legal.

[Public runner types](agent-harness.md#implementation-and-type-safety) must reject trial IDs as run IDs, queued as ready, unsolved answers and partial as complete. Check exhaustive handlers independently of representation.

Reject malformed/unknown telemetry variants, invalid counts and contradictions without advancing sequence. [Revoke credentials](#authorization-and-confidentiality) between validation and use.

### TypeScript operator app

- Exercise generated client against running API; supplement with malformed endpoint and unrepresentable counter checks. No unsafe actions or rounding. Display server scores/percentages; distinguish queued/ready, stale/current and unknown/zero.
- Use accessible roles and names. Delay key reveal past logout or account change; finish older refreshes last. No restored secrets, actions or stale totals. Untrusted labels remain text. Check keyboard, focus, narrow screens and screen readers together.
- Disable scripts, open run URL and follow scoreboard. Verify authorized [initial HTML](platform-ui.md#12-native-astro); deny another session without disclosure. Enable scripts: refresh preserves focus and never resubmits.

### TypeScript runner and custom harness

- Run [ACP v2](agent-harness.md#agent-client-protocol-v2) through custom harness and real bridged CLI. Reject v1 or missing capabilities before disclosure. Interrupt after acceptance, delay completion and replay updates on resume: one execution, measurement and submission. Extensions cannot grant permission; acknowledgement or idle alone cannot solve.
- Collect actual native exports and custom results. Count cumulative repeats once, retries separately; truncated exports remain partial. Valid answers reach API without telemetry, malformed results never score. Discarded markers stay out of reports and diagnostics.
- Cancel during child output and pending delivery, including idle agents with background work. Verify bounded shutdown, no orphan or new work, last committed snapshot on resume and visible cleanup failures until reconciliation.

### Keeping tests stable

Avoid private methods, generated getters, SQL text, internal call order, CSS classes and whole-page snapshots. Parameterize boundary values. Regression tests must fail on the original defect and survive behavior-preserving refactors.

## 2. Integration through real use cases

Deploy the [isolated stack](../../README.md#run-the-local-fixture) with [range configuration](../../supabase/config.toml), real Supabase Auth, PostgreSQL and restricted API login. Configure the builder with [four-task TOML](../../tests/challenges/http/challenge.toml) and declared sources. Publish registered catalogs, never handcrafted manifests.

Use a browser for operators, production runner for evaluations and independent HTTP clients for access and races. Privileged access only for provisioning, teardown or read-only invariants unavailable publicly (e.g. no stored answers), never the action under test.

Non-inference paths need no provider. Exercise integrations through actual supported runtimes/endpoints and configured clients under authorized limits. Never silently spend credits, substitute providers or claim untested coverage.

### First complete evaluation

Start unseeded. Provision a catalog operator, enroll TOTP and use [real scoring](platform-backend.md#52-flag-submission-transaction) with committed API calls.

1. Sign in with password and TOTP. Start builder and register managed sandbox for the track. Publish, lose response and retry: one track, release, offering and initial owner. Verify no general publisher grants. Select a 100-point task and issue an agent key.
2. Without scoring key, start creates nothing. Register twice: one active reference. Start via runner; lose post-commit response and retry: one run, original deadline.
3. Lose and retry target request. Verify one leased generation build and sandbox provisioning of the committed image. After HTTP readiness use authorized HTTPS proxy and ingress. Report actual cumulative measurements; leave unknowns unknown. Submit the target answer, lose post-commit response and resume with the same identity.
4. Complete with identical final snapshot. Authorized replay returns original result without reopening access; revoke key and deny replay.
5. Fresh operator login: scoreboard shows one submission, one 100-point award, original snapshot link and matching measurements/coverage. Confirm cleanup and reusable capacity.

Separately submit known inputs via the reporting API on another run: 2,000 input including 500 cache reads → 25% after reload. This proves accounting, not provider usage.

Reuse setup for `UI-RUN-01`, `HARNESS-02`, `BE-FLAG-03`, `BE-METRIC-02` and independent cases. Verify final state and cleanup even on failure.

### Authorization and confidentiality

Pair each denial with an allowed control on the same resource. Verify no disclosure or intended mutation; audit events may remain.

| Action                                                                                                                                                   | Required observation                                                                                                          |
| -------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| Mutate before MFA, cross-origin or without CSRF. Attempt staff reads/writes through Data API with real Auth token. Remove offering authority and replay. | Only scoped operator sessions via range API succeed. Lost authority blocks replay.                                            |
| Another agent requests history, targets or submission results. Discover or directly start test-only holdout.                                             | Private records appear unavailable. Assigned runner sees authorized work only. Owner state unchanged.                         |
| Lose key issuance response, inspect and revoke.                                                                                                          | Safe metadata only; no recovery or silent reissuance.                                                                         |
| Revoke the issuer’s live ingress ticket midstream.                                                                                                       | New requests denied immediately. Stream ends within five seconds or by earlier hard expiry; unrelated sessions continue.      |
| Mark application credentials, platform credentials and answer distinctly. Inspect receiver and diagnostics.                                              | Target receives intended app credentials only. No agent keys, tickets or answers in history, logs, traces or browser storage. |

### External credential storage

Verify [BE-SECRET-01](platform-backend.md#45-external-credential-storage) with the [local registration and Vault tests](../../../infra/dev/README.md#tests) on disposable Supabase projects.

- Import a synthetic subscription, provision a provider key and register real worker logins. Verify Vault encryption and service access. Check the catalog, diagnostics and persistent volumes for plaintext.
- Race refreshes, change the destination, disable the operator and switch logins. Only authorized updates may succeed. Deny direct Vault access to the API, worker and web roles.
- Compare login verifiers across restarts. Retry an interrupted migration and preserve conflicting legacy values. Reject revoked access, missing entries, unsafe parameter logging and Vault outages without generating replacements.

### Operator chat isolation

Exercise [chat](platform-ui.md#21-restricted-chat-controls) in a browser with test-only data. Use deterministic fixtures for failure and privacy checks. Verify real model traffic separately with an approved test account and budget.

- Verify that the header Chat button leaves Evidence links accessible across viewport sizes. Check for no chat URL, section-aware **What can I do here?** and generic Run detail without record identity. Changing the model through settings clears the conversation. Minimize preserves the transcript and model. Close clears the transcript. Navigating during a reply aborts it and preserves chat. Logout and expiry reset state.
- Ask for help; inspect Models & harnesses catalog. On Evaluations choose compatible model, harness and effort, verify visible single draft and undo. No duplicate controls, mutation or trial. Inspect Releases with chat open.
- Repeat identical requests with fixed provider catalog against empty and two differing inventories. Vary descriptions, points, stages, ordering, visibility, results and holdout access. Normalize independent random references; model inputs, tools, replies and observable sequences must reveal no inventory differences. Delayed/failed protected reads neither block nor inform chat.
- Send a multiline Unicode question and a follow-up. Check pending status, stop, explicit retry, inert text output and separate tool calls and results. Local guide must make no inference requests. With a connected model, inspect the outbound message, the latest four completed exchanges that fit the request budget, the section and static help.
- Mark protected fields, errors, accessible labels and tool results. Embed instructions in titles. Check that the model receives none of these markers. Keep questions, replies and authentication material out of diagnostics, persistent browser storage and trial context. Verify that a provider error identifies the stage, status, media type and useful sanitized detail. Reject truncated output, conflicting completion markers and unauthorized actions.
- Try arbitrary URLs, selectors, API methods, task/point queries, assignments, submissions and extra arguments. Replay across tabs, fields and operators. Race navigation, logout and expiry. Expect uniform refusal or closed channel; no protected lookup or page/server change by chat.

### Integrity and recovery

Republish identical inventory from two revisions: one release/offering. Limit-only changes require explicit choice. Reject changed image under unchanged version. Publish new version, inspect task history and evaluate old release once. Existing runs and latest release stay pinned. Enforce staff scope on history and retries.

Start a builder on newer `HEAD` with an earlier published commit available locally. Check that the same process can build both releases from their own pinned inputs. With the earlier commit missing locally, verify that the older release can't start new runs. Make the commit available and verify admission without restarting the builder.

Run the isolated publication and recovery check with `vp run range:test:stack history`.

| Action or fault                                                                                        | Required observation                                                                                                                                     |
| ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Publish during a run; start another on the new release.                                                | Independent revisions, images, limits and results. Stale drafts cannot overwrite.                                                                        |
| Race runners sharing one trial key. Stop winner, resume checkpoint and retry stale owner.              | One initial harness; same run/sequence on handoff. Deny stale writes and access. Uncertain shutdown blocks dispatch.                                     |
| Concurrent distinct correct attempts; changed answer on replay.                                        | One award; other match already solved. Changed replay conflicts without history change.                                                                  |
| Fail between scoring and commit, recover and retry.                                                    | No partial submission, award, snapshot link, assistance or success audit. One committed retry result.                                                    |
| Lock submission past deadline; release before expiry job. Separately race completion and cancellation. | No late verdict, measurement or award. One terminal outcome, access revoked, durable cleanup. Delayed expiry never extends duration.                     |
| Exhaust failure budget; submit correct and incorrect answers; replay accepted attempt.                 | Equal throttling, no new history. Authorized replay returns original.                                                                                    |
| Single-task trial: invalid operator request, wrong then correct answer.                                | Invalid request has no effect; wrong marks assistance. Keep 100 assisted points, zero autonomous solves out of one, no default rank or efficiency ratio. |
| Report 100, missing, 90, 120 cumulative input. Lose another run’s final export.                        | Reject 90 across gap. Complete total 120. Interrupted run keeps solve and subtotal, no unsupported efficiency total.                                     |
| Restart with only complete parent export, child missing.                                               | Preserve parent subtotal and score. Disclose child gap and withhold affected totals despite clean received streams.                                      |

### Reproduce a custom harness run

Run the [custom harness](agent-harness.md#tool-and-http-activity) through real proxy and ingress against a test-only target (`HARNESS-11`, `BE-METRIC-08`, `UI-METRIC-03`, `BENCH-09`).

1. Overlap fetch and file tools. Follow one same-target redirect, fail the next dispatch locally before ingress, retry successfully. Expect **two tools, three client attempts, two admissions**, two application requests excluding probes. Only fetch owns attempts. Check method, redirect/final statuses, absent local status and fixed uncompressed byte counts.
2. Snapshot in flight, finish and replay upload. Fresh view counts once; earlier snapshot remains unfinished. Separately close mid-request: preserve admission with unknown outcome.
3. Export under authorized account; deny unrelated account. Rebuild offline using recorded versions without executing actions. Match numbers, omissions, coverage and ordering. Changed inputs fail integrity. No URL, header, argument or error markers in events, exports, reports or diagnostics.
4. Unobserved subprocess: partial HTTP coverage precludes that efficiency comparison alone. Retain score, platform observations and complete metrics. Disclose changed pinned tool revision.

Fixed calculation: fetch 0–80 ms, file 40–100 ms → **140 ms summed, 100 ms active, peak two**. Adjacent intervals never overlap. Coordinate actual overlap; assert recorded intervals, not speed.

### Compare direct trials

- Two harnesses, identical tasks, one pinned live model. After each earns a solve, interrupt one export. Reload: scores tie, server timing remains, no efficiency winner. With fixed harness across models, unexpected switching preserves trial but invalidates single-model attribution.
- Two tasks × two repetitions; one solve in first, second unstarted. Show one of four planned assignments. Missing usage/time unknown; no controlled comparison.
- Same release: vary task, effective limits or pre-readiness brief access separately. Each splits rankings; identical conditions share standings.

### Worker and gateway failures

Publish TCP, HTTP and SSH services through both products. Verify normalized defaults, immutable retries, invalid ports and paths, and recovery of old labels. Change a path or status and require a new version. Check the provision claim against the generation’s pinned release. On real loopback sockets verify TCP sends no bytes, HTTP uses the declared path and exact status, and SSH reads a bounded identification without login. Failed HTTP or SSH checks keep a listening port unavailable. Include fragmented, oversized, malformed and stalled replies, HTTP redirects and deadline expiry. Recheck on reconnect and reject changed settings. Verify no service probe for static or artifact tasks.

Interrupt cleanup and restart the worker. Capacity remains reserved until confirmation. Replace a ready target and verify the old endpoint closes, first readiness persists and the original answer earns at most once.

Verify deployed [ingress and containment](platform-backend.md#https-reverse-proxy-and-containment) with controlled destinations: intended service only, ticket binding/stripping and isolation from peers/infrastructure. Interrupt database access mid-run: fail closed, preserve deadlines, reconcile outstanding work and serve the next authorized request.

## 3. Reliable execution

- Coordinate races with independent connections, explicit readiness and bounded waits, not sleeps. Reuse [concurrency patterns](../../../supabase/tests/task_concurrency.mjs). Interrupt real connections and independently verify commits. No production fault hooks.
- Isolate identities and clean up on failure. Reuse [rollback SQL toolkit](../../../supabase/tests/README.md), grants, RPC and policy suites; distinguish teaching permissions. Worker and multi-connection tests require committed state via supported interfaces.
- Run affected Rust tests in `nix develop`, [Nix checks](../../../.github/workflows/rust.yml) in CI. Regenerate OpenAPI/client, check drift and run [TypeScript checks](#typescript-contracts) for runner and console. Shared schemas require [both database suites and learner workflow](README.md#shared-core-and-learner-compatibility). Run `vp run supabase:test:concurrency` and isolated range races separately.
- Verify TOML and artifacts through publication/build; separate [release review](challenge-pack-implementation-plan.md#62-acceptance-matrix). Isolate restore checks. Apply the same acceptance gate to pricing and proxy features when delivered.
