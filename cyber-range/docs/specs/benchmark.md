# Model and harness benchmarks

Compare solves, time and raw resource use on one immutable release. Start with recorded, repeated direct trials. Operators may start trials manually; no scheduler, separate evidence service or inference proxy required.

## 1. Freeze the experiment before the first run

Freeze axis, variants, assignments, repetitions and limits before execution. Retain the plan with results. Each trial pairs one variant, task and repetition with at most one run. Changed plans require new identities, not new releases.

| Axis    | Vary                                                                                  | Keep fixed                                                                          |
| ------- | ------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| Product | The complete system, including harness, model selection, tools or subscription access | Release, assignments, permitted resources and evaluation rules                      |
| Harness | Harness build, instructions, planning, tool orchestration and context management      | Provider, exact model, inference settings, available tools and evaluation rules     |
| Model   | Provider and model                                                                    | Harness build and configuration, instructions, available tools and evaluation rules |

Subscription versus custom API client compares products. Flag unmatched settings. Unknown or switched models preclude single-model attribution.

### Reproducibility and fair assignments

- **Conditions:** pin release, task order, run/target limits, tool versions and permissions, runner environment, concurrency, inference settings and cache conditions. Record actual resources, nonsecret configuration, stable revisions and uncontrolled dependencies (external services, provider changes, hidden caches).
- **Identity:** separate harness build, configuration and instructions from requested and observed models. Record available sampling/reasoning settings; local weights revision, quantization and hardware; routing policy, allowed backends and observed usage per model.
- **Execution:** pin runner, adapters, tool definitions and binaries, lockfiles or image digests, initial workspace, retry/redirect policies, instrumentation and supported seeds. Record negotiated [ACP v2](agent-harness.md#agent-client-protocol-v2) version, schema and SDK revisions, required capabilities and any bridge build. Disclose adapter changes to tool access or behavior.
- **Fairness:** equivalent assignments per repetition; predeclare order, rotating first variant. Start fresh, binding the assigned agent key. Retries resolve to the original run; never replace failures.
- **Cache:** classify isolated, reproducibly prewarmed or uncontrolled. Count warm-up calls and tokens as shared work. Require evidence for cold isolation. Disclose provider sharing; separate unlike conditions.
- **Unseen tasks:** reserve a private [holdout track](platform-backend.md#31-task-and-track-publishing). Only operators start holdout trials. Disclose neutral briefs at first readiness, never upcoming briefs, category hints, author notes, solutions, builds or variant mappings. Rotate exposed content through new releases; changing flags alone is insufficient.

### Inference and measurement choices

Record independently per variant:

| Choice    | Policy                                                                                                                                                                   |
| --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Route     | Direct by default; optional proxy for supported protocols. No silent fallback.                                                                                           |
| Access    | Supported native subscription, API key or local runtime; approved API profile for proxy trials.                                                                          |
| Telemetry | Pin inference, tool and HTTP coverage separately via [adapters](agent-harness.md#telemetry-adapters) or SDK instrumentation. Missing telemetry preserves server results. |

Fix route and access for model or harness comparisons. Efficiency requires equivalent definitions, conditions and coverage.

Before starting, verify server deadlines and runner limits on either route. Hard token/spend caps require enforceable controls (e.g. direct provider/runtime quota). Require effective ceilings for operator-funded billed trials. Reject unenforceable policies; retrospective counts and estimates cannot enforce budgets.

### Evidence

Verify actual builds, settings, isolation, accessible tools and permitted inference paths per trial from run and execution evidence, not digests alone. Keep keys and assignment controls outside harnesses. Record deviations and interventions.

Unproven control, unexpected available paths or intervention make comparisons observational. Record [human assistance](platform-backend.md#53-ranking-and-comparison) even for agent submissions. Control never makes self-reports independent; proxies observe only traversing calls.

### Reproducing a result

**Offline reconstruction:** provide authorized reviewers a versioned export and documented command under live read and holdout restrictions. Preserve:

- Frozen plan, cohort, cutoff, deviations, platform results and clocks, selected snapshots, raw numeric counters, [sanitized activity](agent-harness.md#tool-and-http-activity), ingress and coverage.
- Schema, normalization and calculation versions, ordering, rounding and rate card. Retain evidence, integrity digests and calculation code throughout result lifetime.

Verify digests before calculation. Reproduce counts, durations, ratios, omissions, rankings and eligibility without model calls, tools or network. Label recalculations separately.

**Repeat:** verify immutable, access-controlled references to builds, instructions and starting fixtures. Record repetitions separately with fresh environment, credentials, flags and trial IDs. Disclose missing inputs and drift. Seeds cannot guarantee outputs, latency or external state. Never retain prompts or tool payloads in telemetry.

## 2. Task clocks and attribution

Persist first accepted request, successful readiness and awarded solve per stable run task by server time. Queueing may precede claim. Retries, pauses, failures and replacements never reset clocks.

| Measurement          | Derivation                                                            |
| -------------------- | --------------------------------------------------------------------- |
| Provisioning         | First readiness minus first request, including queue wait and retries |
| Time to solve        | First solve minus first readiness                                     |
| Elapsed to solve     | First solve minus run start, including scheduling and provisioning    |
| Unsolved observation | Time since first readiness for an unsolved task, capped at run end    |
| Incorrect attempts   | Persisted incorrect submissions for that task                         |
| Job duration         | Elapsed server time for the run, including idle and overlapping work  |

Missing or disordered timestamps yield unknown intervals. Distinguish unstarted, never ready, ready unsolved and solved; retain all assignments. Benchmark access, submissions and task proxy calls require readiness and end at solve or closure. Label ordinary runs with earlier brief access separately.

Example: start 12:00, request 12:01, ready 12:02, solve after replacement 12:07 → provisioning 1 minute, solve 5, elapsed 7. Overlap never inflates job duration.

Attribute calls once per task or to shared planning, setup or warm-up. Include shared work in totals. Preserve cross-task session totals without guessing attribution from snapshot differences.

## 3. Inference proxy

**Optional post-MVP:** defer code, credentials, roles and UI until independent metering of supported calls is needed. Start with one protocol. Use the [Rust stack](platform-backend.md#22-rust-backend-stack), separate HTTPS origin, provider credential and restricted database role. Keep direct runs and pricing independent.

Harness owns policy-compliant model selection, context, tools, retries and provider semantics. Proxy authenticates, limits, forwards and measures. Preserve streaming, tool calls and cache controls. No prompt injection, additional caching or silent retries.

### Access and limits

Require live credentials bound to run, issuing key and independently rotatable task/shared scope. Verify upstream. Reject unauthorized models, operations, overrides, redirects and destinations. No provider secrets in harnesses or range credentials upstream.

Bound request/response sizes, concurrency, output, streams, idle and total time. Enforce expiry, cancellation and revocation throughout streams. Fail closed without authorization. Reject hard limits unless remaining budget covers concurrent and uncertain calls.

### Accounting

Authenticate and durably account for admission before dispatch. Count actual attempts once including retries, errors and cancellations. Never redispatch uncertain outcomes. Deduplicate accounting retries and repeated cumulative stream totals.

Apply [measurement rules](platform-backend.md#8-measurements). Keep independent observations separate. Retain only bounded numeric usage, model identity, timing and safe outcomes; never credentials, content or quoted prices.

After closure settle only prior admissions under original scopes. Bound interrupted-call recovery; unresolved usage stays unknown. Show pending, partial or complete coverage per metric with known subtotals. Freeze final reports without changing scores or runner history.

## 4. Report all trials

- **Population:** count every planned trial once. Show start, terminal outcome, harness/infrastructure failures and assistance together. Missing, cancelled or assisted trials make experiments incomplete; withhold controlled claims.
- **Success:** autonomous solves / all planned assignments per variant, including expired, skipped and never-started work. Count once per trial. Show assisted awards separately, never as autonomous. Missing trials have unknown time and usage. Report per-task success, fraction solved by fixed elapsed time, median among solves, unsolved and never-ready counts.
- **Evidence:** show [raw measurements](platform-backend.md#82-measurement-fields), sources and coverage: tokens, cache reads/writes, inference attempts, job duration, turns, tool categories, outcomes, summed/active time, peak concurrency, HTTP attempts, bytes and ingress. Peak input and simultaneous requests require request-level evidence. Flag tokenization differences. Disclose gaps; compare only matching observation boundaries with adequate coverage.
- **Efficiency:** divide input, output, uncached input, inference attempts, tool invocations and HTTP attempts separately by autonomous solves. Include failures, retries and shared overhead. Withhold comparative ratios for incomplete experiments, zero solves or incomplete metric evidence.
- **Cache:** divide summed reads by summed input over the same population. For 900 reads of 1,000 inputs and 100 of 200, the rate is 1,000/1,200 = **83.33%**. One solve means 200 uncached tokens/solve even if the second task failed. Never reward hit rate alone.
- **Optional [price estimates](platform-backend.md#85-token-pricing):** supplementary only. Per-solve estimates require the same eligibility plus complete trial prices under one revision.

## 5. Acceptance

Apply [end-to-end acceptance](test-plan.md#end-to-end-acceptance): freeze test-only assignments through the console; run actual harnesses and direct model endpoints. Interrupt work rather than fabricate gaps. Reload committed reports. Verify any proxy against native usage. Never publish test results as model comparisons.

| ID       | Observable result                                                                                                                                                                                                  |
| -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| BENCH-01 | Fix a model across harnesses and a harness across models. Detect drift and duplicate starts. Missing trials stay in the planned denominator without invented runs or measurements.                                 |
| BENCH-02 | Overlap tasks, replace a target and retry a submission. First readiness and solve stay fixed. Never-ready tasks remain assigned.                                                                                   |
| BENCH-03 | Reconcile shared calls, cache writes, reasoning, retries and repeated stream totals. SDK counts cannot alter proxy totals.                                                                                         |
| BENCH-04 | When metering, race the final budget, revoke access midstream and restart after a lost response. No duplicate spend, false zero, permanent pending work or late scoring.                                           |
| BENCH-05 | Deny holdout discovery, direct starts and unauthorized scopes. Keep secrets out of logs. Assisted awards remain visible without autonomous credit. Intervention or metering alone cannot establish control.        |
| BENCH-06 | Reproduce the weighted cache example, include failed work and disclose cache conditions. Incomplete evidence supports no efficiency winner.                                                                        |
| BENCH-07 | Run a custom harness against two models directly. Reject unenforceable hard limits before spending. A model switch or another trial’s evidence cannot support single-model attribution.                            |
| BENCH-08 | Compare a subscription product and an API harness. Equal counts under the same applicable tariff yield equal estimates regardless of quotes. Missing rates leave results intact. Direct runs have no proxy access. |
| BENCH-09 | Rebuild a report offline from the original evidence. Preserve counts, coverage, timings, ranking and eligibility. Detect a changed build before a repeat.                                                          |
