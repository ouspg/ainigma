# Model and harness benchmarks

A benchmark compares systems on one immutable release. Its primary results are solves, time and raw resource use. It must remain possible to tell which work failed, what was measured and how much of the comparison was controlled.

Start with direct inference, a recorded experiment and repeated runs. An operator can start each planned trial manually. A scheduler, separate evidence service and inference proxy are unnecessary for this first comparison.

## 1. Freeze the experiment before the first run

A **variant** is a system configuration. A **trial** is one planned repetition of that variant on the assigned tasks. Record the comparison axis, variants, assignments, repetitions and limits before starting. Keep that plan with the results. A changed experiment gets its own identity and can reuse a release.

| Axis    | Vary                                                                                  | Keep fixed                                                                          |
| ------- | ------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| Product | The complete system, including harness, model selection, tools or subscription access | Release, assignments, permitted resources and evaluation rules                      |
| Harness | Harness build, instructions, planning, tool orchestration and context management      | Provider, exact model, inference settings, available tools and evaluation rules     |
| Model   | Provider and model                                                                    | Harness build and configuration, instructions, available tools and evaluation rules |

Comparing Claude Code on a subscription with an API-based custom client measures **products**. Running two clients with the same model, access and tool permissions can measure **harnesses**. Running one unchanged client with two models can measure **models**. Flag any setting that cannot be matched. An unexpected switch or unknown model selection within a trial prevents attributing its result to a single model.

### Reproducibility and fair assignments

- Pin the release, task order, run and target limits, tool versions and permissions, runner environment, concurrency, inference settings and cache conditions. Record the actual resources available. Keep nonsecret configuration and stable revision identifiers sufficient to reproduce the experiment.
- Identify the harness build, configuration and instructions separately from the model. Record requested and observed models, sampling and reasoning settings where available. For local models include weights revision, quantization and hardware. For routed products preserve the selection policy, allowed backends and observed usage by model.
- Pin the runner, adapters, tool definitions and binaries, dependency lockfiles or image digests, initial workspace, retry and redirect policies, enabled instrumentation and any supported random seeds. Record what could not be fixed, including external services, provider revisions and hidden cache state.
- Record the negotiated [ACP version](agent-harness.md#agent-client-protocol-v2), schema and SDK revisions, required capabilities and any bridge build. Disclose differences in tool access or behavior introduced by an adapter.
- Give variants equivalent assignments within each repetition. Record the execution order in advance and rotate which goes first. Start each trial with fresh working state. Bind the assigned agent key when starting. One planned trial can create at most one run. A retry resolves to that run. Never replace a failed trial with a better attempt.
- Record cache conditions as isolated, deliberately prewarmed with a fixed procedure, or uncontrolled. Include warm-up calls and tokens as shared work. Require evidence before claiming cold-cache isolation. Disclose provider-managed sharing and separate unlike conditions.
- Reserve a private holdout track for claims about unseen tasks. Keep it out of agent discovery and ordinary run creation. Only operators may start its trials. Give each harness the neutral brief at first readiness. Withhold upcoming briefs, category hints, author notes, solutions, build details and variant mappings. Rotate exposed content through new releases. A new flag alone does not make a familiar task unseen.

### Inference and measurement choices

Record these choices independently for each variant.

| Choice           | Options                                                                                                                                                                                                                 |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Inference route  | Direct by default. Optional proxy for supported protocols. Never switch silently on failure.                                                                                                                            |
| Access mode      | Supported native subscription, API key or local runtime. A proxy trial uses an approved API profile.                                                                                                                    |
| Telemetry source | Pin coverage separately for inference, tools and HTTP. Use [native or custom adapters](agent-harness.md#telemetry-adapters) or SDK instrumentation where available. Uninstrumented clients remain eligible for scoring. |

Keep route and access mode fixed for a model or harness comparison. Compare efficiency only where definitions, conditions and coverage are equivalent. A variant with no usable telemetry still contributes its server-observed results.

Check required limits before starting. Apply server deadlines and runner resource limits on both routes. A hard token or spending cap requires enforceable controls, such as a provider or runtime quota on direct runs. Require an effective ceiling for operator-funded billed trials. Reject a configuration that cannot meet the policy. Retrospective counts and estimated prices cannot enforce a budget.

### Evidence

For a controlled result, verify the recorded build, settings, task isolation, accessible tools and allowed inference paths for that trial. Keep the agent key and assignment controls outside the harness. Record operator interventions and actual deviations. Use the existing run record and trustworthy execution evidence where available. A digest alone establishes neither execution nor isolation.

Classify a comparison as observational if control cannot be demonstrated, an unexpected path was available or an operator intervened during a trial. Record [human help](platform-backend.md#53-ranking-and-comparison) as assistance even when the agent submits the answer. A controlled environment does not turn self-reported counters into independent observations. A proxy sees only traffic that reaches it.

### Reproducing a result

**Rebuild the report offline.** Preserve the frozen experiment, cohort and cutoff, observed deviations, platform results and clocks, selected snapshots and raw numeric counters, [sanitized activity](agent-harness.md#tool-and-http-activity), gateway observations and coverage. Pin the schema, normalization and calculation versions, ordering and rounding rules and any rate card.

Provide authorized reviewers a versioned export and a documented command to rebuild the report. Apply the same access and holdout restrictions to exports as to live reads. Retain the evidence, its integrity digests and calculation code for the life of the result. Verify the inputs against the recorded digests before calculation. The original inputs must reproduce counts, durations, ratios, missing values, rankings and eligibility without model calls, tool execution or network access. Label recalculations separately.

**Repeat the experiment.** Keep immutable references to approved builds, instructions and starting fixtures in their access-controlled sources. Verify those inputs before running in a fresh environment. Use new credentials, flags and trial identities. Record a new repetition separately from the original experiment. Disclose missing inputs and drift. Exact model output, latency and external state can vary even with the same seed. Never retain prompts or tool payloads in telemetry to make a run repeatable.

## 2. Task clocks and attribution

Record **first accepted target request**, **first successful readiness** and **first awarded solve** on the stable run task, using server time. Queueing can precede worker claim. Retries, pauses, failures and replacements never reset these times.

| Measurement          | Derivation                                                            |
| -------------------- | --------------------------------------------------------------------- |
| Provisioning         | First readiness minus first request, including queue wait and retries |
| Time to solve        | First solve minus first readiness                                     |
| Elapsed to solve     | First solve minus run start, including scheduling and provisioning    |
| Unsolved observation | Time since first readiness for an unsolved task, capped at run end    |
| Incorrect attempts   | Persisted incorrect submissions for that task                         |
| Job duration         | Elapsed server time for the run, including idle and overlapping work  |

Leave an interval unknown if a required timestamp is missing or out of order. Distinguish never started, requested but never ready, ready but unsolved, and solved. All assigned tasks stay in the denominator. Reject early benchmark submissions. Release task access only at readiness. Enforce the same window for task-scoped proxy calls. End task work at solve or run closure. Ordinary runs may have disclosed the brief earlier, so label them separately.

For example, a run starts at 12:00. A task is requested at 12:01, ready at 12:02 and solved at 12:07 after a replacement. Provisioning took one minute, time to solve was five minutes and elapsed to solve was seven minutes. Concurrent tasks do not add to job duration.

Assign a measured call once to one task or to shared work such as planning, setup or warm-up. Keep shared work in run totals. A native session spanning tasks may yield only a run total. Leave task attribution unknown when the source cannot distinguish it. Subtracting successive submission snapshots does not establish who used those tokens.

## 3. Inference proxy

**Optional, after the first MVP.** Defer all proxy-specific code, credentials, database roles and UI controls. Consider adding the proxy only if a comparison requires independent measurement of calls that can pass through it. Start with one provider protocol. The harness keeps model selection within policy, context, tools, retry decisions and provider semantics. The proxy authenticates, limits, forwards and measures. It must preserve supported streaming, tool calls and cache controls without injecting prompts, adding a cache or silently retrying.

Use the [Rust stack](platform-backend.md#22-rust-backend-stack) with a separate HTTPS origin, provider credential and restricted database role. Keep it independent of direct runs and pricing.

### Access and limits

Accept only live credentials bound to the run, issuing agent key and task or shared scope. Rotate each scope independently. Reject out-of-policy models, operations, overrides, redirects and destinations. Verify the approved upstream. Keep provider secrets out of the harness and range credentials out of upstream requests.

Bound requests, responses, concurrency, output, streaming, idle time and total time. Enforce expiry, cancellation and revocation throughout a stream. Fail closed on unavailable authorization. For a promised hard limit, concurrent and uncertain calls must fit within the remaining budget. If that cannot be guaranteed, reject the configuration.

### Accounting

Count each actual provider attempt once, including retries, errors and cancellations. Authenticate and durably account for admission before dispatch. Never repeat a dispatch after an uncertain result. Accept identical accounting retries once. Repeated cumulative stream reports cannot inflate totals.

Attribute late measurements to their original scope. Record only bounded numerical usage, model identity, timing and safe outcome metadata. Exclude credentials, content and reported prices. Apply [shared measurement rules](platform-backend.md#8-measurements). Independent provider and harness observations remain separate.

After closure only previously admitted work may finish accounting. Bound recovery of interrupted calls and mark unresolved usage unknown. Distinguish pending, partial and complete coverage per metric. Preserve known subtotals. Freeze final reports without changing scores or runner history.

## 4. Report all trials

- Account for each planned trial once. Show whether it started, how its run ended, any harness or infrastructure failure and any assistance. A harness failure followed by run expiry describes one trial. A missing, cancelled or assisted trial makes the experiment incomplete. Withhold controlled claims for incomplete experiments.
- Divide autonomous solves by all planned task assignments for the variant, including expired, skipped and never-started work. Count a task once per trial. Preserve assisted trials and their raw awards separately. No solve from an assisted run contributes to autonomous results. A missing trial has unknown duration and usage. Show per-task success, the fraction solved by a fixed elapsed time and the median time among solves alongside unsolved and never-ready counts.
- Show raw input, output, cache reads and writes, inference attempts, job duration, turns and tool time with sources and coverage. Include peak input and simultaneous requests only with request-level evidence. Flag tokenization differences across models.
- Show tool invocations by category, outcomes, summed and active time, peak concurrency, HTTP attempts, transferred bytes and gateway admissions. Compare each measure only across matching observation boundaries with adequate coverage. Disclose unobserved work and exclude affected metrics from comparisons.
- Divide total input, output, uncached input, inference attempts, tool invocations and HTTP attempts **separately** by autonomous solves. Include failed work, retries and shared overhead in each numerator. Withhold comparative efficiency ratios for incomplete experiments, zero solves or incomplete evidence for the metric. Never reward cache hit rate alone.
- Divide summed cache reads by summed input over the same population. For example, 900 reads from 1,000 input tokens and 100 reads from 200 yield 1,000 / 1,200 = **83.33%**. With one solve, uncached input per solve is 200 tokens, even if the second task failed.
- Show optional [estimated token prices](platform-backend.md#85-token-pricing) only as supplementary information. A per-solve estimate follows the same eligibility rules and requires complete trial prices under one rate revision.

## 5. Acceptance

Exercise direct trials without deploying a proxy. For later proxy support, use a disposable provider fixture for faults and verify the protocol against native usage with synthetic inputs.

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
