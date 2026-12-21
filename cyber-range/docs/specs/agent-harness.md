# Ainigma range evaluation runner

The **harness** owns inference, tools, context and retries. The **runner** starts or attaches to it, coordinates assignments and collects results and measurements.

## Implementation and type safety

Build the standalone Node.js runner CLI, adapters and custom harness under [TypeScript standards](README.md#typescript-standards), independently of console and Rust API. Use the generated [range client](platform-backend.md#7-api-contract). Isolate each harness; external ones may use any language.

Use exhaustive readonly discriminated unions: require variant fields, forbid contradictions. Give identities, credentials and units distinct validated types. Keep constructors and transitions with invariant owners.

| Boundary    | Public guarantee                                                                                                 |
| ----------- | ---------------------------------------------------------------------------------------------------------------- |
| Assignment  | Benchmark requires trial and bound key identity; ordinary starts forbid assignments.                             |
| Target      | Only ready targets expose validated endpoints. Closed runs allow history and authorized replay, never new work.  |
| Result      | Only candidates carry answers. Distinguish unsolved, cancelled and failed.                                       |
| Measurement | Unknown has no count; zero is measured. Partial subtotals cannot satisfy full coverage.                          |
| Authority   | Agent key only to control API; ticket only to assigned HTTPS origin. Reports cannot claim platform observations. |

Validate arguments, environment, provider data, child output and resumed state. Recheck authority, ownership and deadlines at use. Construct telemetry from allowlisted fields, never spread inputs.

Serialize [immutable snapshots](platform-backend.md#81-snapshot-ordering). Classify unsuccessful results and rejected promises as retryable, terminal or invariant failures. Bound concurrency and buffers. Propagate cancellation; await cleanup and confirm owned subprocess exit before freeing resources.

## Agent Client Protocol v2

**Require [ACP v2](https://agentclientprotocol.com/protocol/v2/overview) for every control session.** Runner is client; custom harness implements the agent directly. Prefer native v2, otherwise pin a CLI/RPC bridge preserving the product’s loop, calls and permissions. Reject incompatible integrations.

- **Initialize:** reserve local [stdio](https://agentclientprotocol.com/protocol/v2/transports) protocol streams for ACP. Pin preview schema and [TypeScript SDK](https://github.com/agentclientprotocol/typescript-sdk#experimental-acp-v2). [Verify](https://agentclientprotocol.com/protocol/v2/initialization) v2 and required capabilities before disclosure. No downgrade or implicit permissions.
- **Operate:** use ACP for creation, resume, prompts, progress, tool updates, permissions, cancellation and close. [Acknowledgement](https://agentclientprotocol.com/protocol/v2/prompt-lifecycle) means acceptance, not completion. Track foreground state; stop and verify background cleanup even when idle.
- **Reconnect:** reconcile original assignment and [session](https://agentclientprotocol.com/protocol/v2/session-setup) first. Uncertain acceptance: report and stop, never resend. Apply ordered updates; merge by session and tool call ID. Replay cannot execute, recount or resubmit.
- **Decode:** tolerate [permitted extensions](https://agentclientprotocol.com/protocol/v2/extensibility), reject malformed known messages and deny operations requiring unknown semantics. Map to closed types. Exclude raw ACP from logs and evidence.

The [API](platform-backend.md#7-api-contract) owns run state, scoring and measurements. Separate private results from [telemetry](#telemetry-adapters). Deduplicate across channels. ACP progress may supplement activity; context usage proves neither consumption, cache efficiency nor HTTP coverage.

## Run ownership and reporting

Verify the API origin and use only an operator-issued agent key, never database, grading, worker or operator credentials. Before dispatch confirm [ownership](platform-backend.md#51-run-lifecycle). On resume reconcile run, task, deadline and accepted sequence. If previous execution may still run, record interruption and stop.

1. Verify benchmark assignment, bound key, build, model settings, route and adapter against the [frozen experiment](benchmark.md#1-freeze-the-experiment-before-the-first-run). Report mismatches. No replacement trial after failed or uncertain starts.
2. Start fresh with recorded tools, permissions and limits. At readiness request an [ingress ticket](platform-backend.md#43-ingress-tickets); send `X-Ainigma-Ticket` only to the assigned HTTPS origin. Give the harness the control brief (deadline, optional iteration limit, prompt visibility flags, assigned stage keys and scoped target URL), never agent key or run-wide token. Keep task keys, task/app names, challenge descriptions and solution hints out of the model-visible prompt. Identify the security auditor's assignment, give the target URL and describe the available tools. Show the remaining time independently of stage visibility. Only when `show_stage_count` is true, show the count and an answer example using the assigned keys. Otherwise say the stage count is unknown, ask the auditor to verify completeness before submitting and use the same numbered example for every assignment. Resolve stage numbers starting at 1 in assignment order, preserving explicit stage keys and rejecting duplicate references to a stage. Return one flag per stage in a single answers object. Frame the model-visible user prompt as a security audit whose successful outcome is returning the correct flag or flags. Enforce TLS, scope and revocation; keep platform credentials out of application requests. A scoped local forwarder is one option. Report the visible model system guidance, task prompts, assistant thinking traces, assistant messages, session terminal reasons, failed iteration reasons and tool arguments/results over the operator diagnostic stream so the console can show the model conversation as the model saw it. The custom harness must require a non-empty reason when the model reports unsolved and report that reason as the session terminal reason.
3. Accept only explicit private results from the assigned session, including bridged CLIs. Progress, tool output and exit status never supply answers. Submit candidates immediately with the latest valid snapshot, even without measurements. Server verifies and timestamps.
4. Maintain one cumulative sequence per run. Retry identical content and identity. Reconcile interruptions against server history; report unresolved outcomes rather than creating attempts.
5. Stop task work on solve; stop everything on closure, authority loss or deadline. Close channels and clean up. Bound final collection before voluntary completion by the deadline; retain partial data.

Prefer separate task sessions. Attribute cross-task planning to shared work; preserve unattributable session totals without guessing.

## Inference options

**Direct only for MVP.** Use approved provider clients, subscription sign-in or local runtimes. Only trusted clients retrieve [Vault credentials](platform-backend.md#45-external-credential-storage) in memory. Isolate participants, tools and reporting. Never reuse subscription tokens as API keys. Disclose isolation limits; stop on unmet mandatory controls.

Custom harnesses may use any policy-approved model. For example, compare models with fixed build, instructions, tools, API mode and collector. Within-trial routing measures a product; report observed usage by model. Time limits drive normal termination. Evaluation configuration controls whether the harness shows the remaining time to the model each turn; iteration limits are optional configuration, not a default cap.

**Optional post-MVP [proxy](benchmark.md#3-inference-proxy).** Only proxy trials receive scoped credentials. Configure the approved origin; remove inherited provider credentials and alternative endpoints. Never fall back on failure, denial or exhaustion. Separate runner and proxy observations.

## Telemetry adapters

Pin each lightweight adapter with its client. Verify candidate sources on actual runs before claiming coverage. Choose one primary reported inference source per variant.

| Harness     | Candidate source                                                             | Accounting check                                                                                                      |
| ----------- | ---------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| Claude Code | [OpenTelemetry metrics](https://code.claude.com/docs/en/monitoring-usage)    | Isolate the session. Respect delta or cumulative exports. Include ordinary input, cache reads and creation once each. |
| Codex       | [Non-interactive JSONL](https://developers.openai.com/codex/noninteractive/) | Read turn usage. Check which counters include cache reads and reasoning. A turn can contain several calls.            |
| Pi          | [RPC session statistics](https://docs.pi.dev/latest/rpc-commands)            | Read fresh-session totals. Replace previous cumulative observations and normalize cache categories.                   |
| Custom      | [Versioned usage and activity records](#custom-harness-interface)            | Capture tool dispatch and HTTP attempts. SDK instrumentation can supply inference measurements independently.         |
| None        | Result channel only                                                          | Preserve score, server timing and any independent observations. Leave unobserved usage unknown.                       |

Apply [measurement definitions](platform-backend.md#82-measurement-fields). Retain numeric counts, timings, model identities and coverage. Immediately discard quotes and content; never log native streams, prompts, tools’ payloads, answers, credentials or responses. Bound inputs, queues, events and waits. Lost exports, unsupported versions, ambiguous resets or unclean exits invalidate affected totals.

## Custom harness interface

Receive tasks through [ACP v2](#agent-client-protocol-v2); return candidates or explicit unsolved results privately. Require an explanatory reason for every unsolved report and include it in the operator-visible terminal reason. Propagate a model provider failure to the failed iteration event, session terminal reason, and run close reason instead of replacing it with a generic failure. Retry transient model unavailability up to ten consecutive attempts with a slowly increasing delay before failing. Distinguish malformed results and harness failures. Preserve elapsed time and known usage for every outcome. Evaluation inference stays runner-mediated over the private fd 4 channel: the Rust API reads the plan owner's Vault-backed provider credential and returns completions, so the harness receives no raw provider credential, address or header values. Each evaluation configuration freezes its tool-calling mode and custom-harness audit tools (`http` and `shell`, default `http`); the runner sends canonical messages and MCP-shaped tool definitions, and the API translates them through a provider-neutral tool-calling codec. Bound each trial's inference requests by reserve-before-dispatch without a fixed per-trial request cap.

**Instrument every custom tool invocation and HTTP attempt from the first benchmark.** Third-party coverage may be partial or absent. Declare observed paths and sources before dispatch. Unknowns limit comparisons, not scores.

Send versioned records on runner-bound session/task or shared channels. Producers cannot set scope, provenance, price or scoring time. Isolate result and measurement channels from tools, including nested and background work.

### Tool and HTTP activity

Observe only evaluated activity, including direct fetches, tools, subprocesses, browser resources and nested agents. Account for model calls separately. Exclude runner reporting, administration and health checks.

| Observation | Count once for                                                                                                       | Retain                                                                                                           |
| ----------- | -------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Tool        | Each invocation reaching the dispatcher, including denials, failures, retries and cancellations                      | Approved tool code and category such as shell, file, browser, HTTP, MCP or delegation                            |
| HTTP        | Each request dispatched to the transport, including each redirect hop, automatic retry and failure before a response | Approved method, target or other destination class, status if received, request and response body bytes observed |

- Record starts and outcomes. Link retries to predecessors and children to known tools or turns. One tool may dispatch multiple requests; streams count once, cache hits without dispatch never count. Measure encoded body bytes before decoding, excluding headers/framing. Preserve partial transfers; unknown differs from zero.
- Use runner-assigned session IDs and scoped opaque attempt IDs. Record session start, per-session sequence, monotonic relative start, duration and bounded outcome. Preserve overlapping intervals. Distinguish timeout, cancellation, denial and transport failure from HTTP status. Never score from client clocks. Restart collectors with new sessions for new work; retain retransmission identities.
- Allowlist metadata in measurement storage and exports. Exclude commands, arguments, paths, URLs, queries, headers, cookies, bodies, tool output, free-text errors and credentials. Map unknown methods/tools to fixed fallbacks, never caller labels to IDs.
- Store captured HTTP exchanges in the operator-authorized diagnostic stream. Include the observed URL, headers and bounded text bodies with authentication material redacted. Mark content that is unavailable or truncated. The diagnostic stream is separate from measurement and scoring.
- Operators can follow lifecycle events and reported counters. A future conversation stream for benign or synthetic runs uses a separate operator-authorized channel with cursor pagination and explicit deletion instead of a fixed event budget. Capture the visible messages shown to the model without redaction for the operator-authorized trial view. Exclude provider credentials and private reasoning. Keep conversation content separate from scoring evidence.
- Child-session logs are optional. Let each evaluation configuration opt into collection from a supporting harness. Record the requested and effective setting, parent and child session IDs, declared capabilities and coverage. Report unavailable logs when the harness lacks support.

### Inference usage

Illustrative terminal event (one line in JSON Lines). Verify two independent integrations before fixing fields or transport.

```json
{
  "schema_version": 1,
  "type": "attempt_end",
  "attempt_id": "call-17",
  "provider": "example-provider",
  "model": "model-a",
  "outcome": "success",
  "duration_ms": 830,
  "usage": {
    "input_tokens": 1200,
    "cached_input_tokens": 900,
    "cache_write_input_tokens": 100,
    "output_tokens": 200,
    "reasoning_tokens": 50
  }
}
```

Here, 75% cache hits leave 300 uncached tokens including 100 writes; output includes 50 reasoning tokens. Count each stream once, retries separately and failures even without usage. Never infer tokens from text length.

### Delivery and coverage

Persist expected sessions (including children) and sources before dispatch. Reconcile exports across restarts. Missing sessions, children or session ends preclude complete delivery even when received streams close cleanly.

For tools, HTTP and inference separately, reconcile sequences, starts, outcomes and final dispatch counts. Deduplicate each phase by session, kind and attempt; reject conflicts. Preserve unmatched starts with unknown outcome and duration. Report drops, gaps, unsupported paths and incomplete fields per source. Opaque subprocesses or browsers may limit HTTP alone.

Attach validated events to their first [cumulative snapshot](platform-backend.md#81-snapshot-ordering). Bound buffers, record size and flush time; never delay solves. Preserve subtotals and mark affected coverage incomplete on loss. Complete reports remain self-reported.

## Acceptance

Apply [end-to-end acceptance](test-plan.md#end-to-end-acceptance) to the configured production runner, harness, ACP, provider, API and workers. Verify score, evidence and cleanup from a fresh client. Saved exports cannot prove integration. Include the optional proxy when delivered.

| ID         | Observable result                                                                                                                                                             |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| HARNESS-01 | Two runs for one agent keep independent histories. Unauthorized reads and revoked keys fail.                                                                                  |
| HARNESS-02 | Lose a response after commit and resume. One submission and one snapshot association survive. Changed replay conflicts.                                                       |
| HARNESS-03 | Equal counts with different provider quotes yield equal telemetry. Unknown counters stay distinct from zero.                                                                  |
| HARNESS-04 | Completion, cancellation and expiry stop work and preserve the distinction between complete and partial collection.                                                           |
| HARNESS-05 | Rotate and expire credentials. No control credentials reach a target. Revocation ends access.                                                                                 |
| HARNESS-06 | Two harnesses use the same live provider endpoint. Isolate task scopes and independently rotate proxy credentials. No silent fallback.                                        |
| HARNESS-07 | Interleave two tasks and shared work. Lose one entire session export across a restart. Preserve known subtotals and distinguish runner, platform and optional proxy coverage. |
| HARNESS-08 | Without a proxy, run each supported Claude Code, Codex and Pi integration. Verify normalization, cumulative reports, missing fields, isolation and content-free diagnostics.  |
| HARNESS-09 | Use two custom backends. Replay and conflict an attempt, retry with a new identity and interrupt collection. Detect missing results and forged scopes.                        |
| HARNESS-10 | An uninstrumented local harness earns a valid score and server timing. Reject malformed results. Leave usage unknown without requesting proxy access.                         |
| HARNESS-11 | Record nested and parallel tools, redirects, retries and failures. Replayed events add nothing. Missing subprocess visibility limits HTTP coverage only.                      |
| HARNESS-12 | Require v2 directly or through a bridge. Reject incompatible peers before task disclosure. Resume without duplicate work and stop background activity on closure.             |
