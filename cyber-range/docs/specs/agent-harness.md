# Ainigma range evaluation runner

The **harness** is the system under test, such as Claude Code, Codex, Pi or a custom program. It owns model calls, tools, context and retries. The **runner** starts or attaches to that harness, coordinates the assigned work, receives results and collects measurements.

## Implementation and type safety

Build the standalone runner CLI, adapters and Ainigma’s custom harness in TypeScript on Node.js under the [Vite+ standards](README.md#typescript-standards). Keep the runner independently buildable from the operator app and Rust API. Use the generated TypeScript client for the [range API](platform-backend.md#7-api-contract). Run each harness in isolation. External harnesses can use any language.

**Make invalid combinations impossible to construct through public domain functions.** Use readonly discriminated unions with required fields for each variant, forbid contradictory fields and handle every variant exhaustively. Use distinct validated types for identities, credentials and units that share a representation. Keep constructors and state transitions with the code that owns their invariants.

| Boundary    | Guarantee                                                                                                                                                                   |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Assignment  | A benchmark start requires the assigned trial and bound key identity. An ordinary start cannot carry a benchmark assignment.                                                |
| Target      | Only a ready target exposes a validated endpoint. A closed run permits history and authorized replay but cannot start new work.                                             |
| Result      | Only a candidate result carries an answer. Unsolved, cancelled and failed outcomes stay distinct.                                                                           |
| Measurement | Measured zero is a value. Unknown has no count. A partial observation may carry a subtotal. Only a complete measurement qualifies for a comparison requiring full coverage. |
| Authority   | An agent key cannot be passed as a target credential. The reported event type cannot claim a platform observation.                                                          |

Recheck live authorization, ownership and deadlines at the operation boundary. A previously valid object can become stale. Validate arguments, environment, provider data, child output and resumed state before use. Build telemetry from allowed fields so secrets cannot propagate through object spreads.

Serialize changes to a run’s snapshot sequence. Keep accepted snapshots immutable. Handle retryable, terminal and invariant failures explicitly, including rejected promises and unsuccessful results. Bound concurrent work and stream buffers. Propagate cancellation, await cleanup and confirm owned subprocesses have exited before releasing their resources.

## Agent Client Protocol v2

**Require [Agent Client Protocol v2](https://agentclientprotocol.com/protocol/v2/overview) for every runner-to-harness control session from the MVP.** The runner is the ACP client. Ainigma’s custom harness implements the agent side directly. Use native v2 when available. Otherwise a pinned adapter must expose v2 to the runner and translate to the product’s CLI or RPC interface. Preserve the product’s own agent loop, model calls and permission policy. Reject an integration that cannot meet the required behavior.

- Use [stdio](https://agentclientprotocol.com/protocol/v2/transports) for local agents. Reserve its protocol streams for ACP. Pin the v2 schema revision and [TypeScript SDK](https://github.com/agentclientprotocol/typescript-sdk#experimental-acp-v2) for reproducibility. The protocol is currently in preview. Verify version 2 and required session capabilities during [initialization](https://agentclientprotocol.com/protocol/v2/initialization) before disclosing the task. Refuse downgrades. Allow only permissions explicitly granted by the trial policy.
- Use ACP for session creation and resume, prompts, progress, tool updates, permission decisions, cancellation and close. A [prompt acknowledgement](https://agentclientprotocol.com/protocol/v2/prompt-lifecycle) confirms acceptance. Track foreground completion through state updates. An idle agent can still have background work. On closure stop that work and verify cleanup independently.
- On reconnect, reconcile the original assignment and [session](https://agentclientprotocol.com/protocol/v2/session-setup) before sending more work. If prompt acceptance cannot be established, report the uncertainty and stop instead of resending. Apply updates in order and merge tool updates by session and tool call ID. Replayed history cannot trigger tool execution, duplicate counts or a fresh submission.
- Follow v2’s [extension rules](https://agentclientprotocol.com/protocol/v2/extensibility) at the boundary. Tolerate permitted extensions. Reject malformed known messages and deny operations that depend on unknown behavior. Map supported inputs into closed domain types. Keep raw ACP content out of logs and benchmark evidence.

The [Rust API](platform-backend.md#7-api-contract) still owns run state, scoring and measurement storage. Use separate channels for private answer submission and range [telemetry](#telemetry-adapters). ACP progress can supplement reported activity. Context usage does not establish consumed tokens, cache efficiency or HTTP coverage. Count each observation once even when two channels report it.

## Run ownership and reporting

Use the [range API](platform-backend.md#7-api-contract) with an operator-issued agent key. The runner needs no database, grading, worker or operator credentials. Verify the API origin and protect the key. Confirm [runner ownership](platform-backend.md#51-run-lifecycle) before dispatch. On resume check the run, release, deadline and accepted measurement sequence. If a replacement cannot confirm the previous execution stopped, record the interruption and stop.

1. For a benchmark verify the assignment, bound key, build, model settings, route and adapter against the [recorded experiment](benchmark.md#1-freeze-the-experiment-before-the-first-run). Report a mismatch. A failed or uncertain start cannot create a replacement trial.
2. Run the approved harness in a fresh environment with the recorded tool permissions and resource limits. At first readiness provide the neutral brief, deadline and access only to the assigned target. Keep the agent key and run-wide token outside the harness. A scoped local forwarder is one option for ordinary HTTP clients.
3. Use a private result channel independent of telemetry. Accept only an explicit result from the assigned session, including for bridged CLIs. Progress text, tool output and process exit alone cannot supply an answer. Submit a candidate answer promptly with the latest valid snapshot, even if no measurements are known yet. The server verifies the answer and records time. Never wait for a final usage export to record a solve.
4. Use one cumulative sequence per run. Retry the same logical submission with the exact original content and identity. After interruption reconcile against server history. Report unresolved outcomes instead of silently resubmitting a new attempt.
5. Stop task work on solve. Stop remaining work on closure, loss of authority or deadline. Close local channels and clean up resources. Before voluntary completion allow a bounded final collection within the deadline. Preserve partial data when collection cannot finish.

Keep platform credentials out of target requests. Enforce TLS, scope and revocation when forwarding. Give each task a distinct session when possible and record cross-task planning as shared work. Where a client only provides a single session total, preserve it and leave attribution unknown.

## Inference options

**The first MVP supports direct inference only.** Use the harness’s normal provider client, supported subscription sign-in or local runtime. A custom harness can run any model it supports under the approved policy. Keep provider credentials in the client’s authorized environment, isolated from tools and reporting. Never repurpose a subscription token as an API key. Disclose isolation limitations. Stop if a mandatory control cannot be met.

For example, pin a custom harness build, its instructions and tools. Run the same tasks once with model A and once with model B using the same API mode and collector. If the harness routes between the two during a trial, report the observed usage by model and treat the routing system as a product.

**Optional inference proxy after the MVP.** Only a [proxy trial](benchmark.md#3-inference-proxy) obtains scoped inference credentials. Configure the supported client against the approved inference origin. Remove inherited provider credentials and disable alternate endpoints. Never fall back to direct calls on denial, exhaustion or failure. Keep the proxy’s measurements separate from the runner’s.

## Telemetry adapters

Use a lightweight adapter for each supported client output. Pin the adapter and client versions together. Check these candidate inputs against real fixtures before promising coverage. Select one primary reported source for inference per variant.

| Harness     | Candidate source                                                             | Accounting check                                                                                                      |
| ----------- | ---------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| Claude Code | [OpenTelemetry metrics](https://code.claude.com/docs/en/monitoring-usage)    | Isolate the session. Respect delta or cumulative exports. Include ordinary input, cache reads and creation once each. |
| Codex       | [Non-interactive JSONL](https://developers.openai.com/codex/noninteractive/) | Read turn usage. Check which counters include cache reads and reasoning. A turn can contain several calls.            |
| Pi          | [RPC session statistics](https://docs.pi.dev/latest/rpc-commands)            | Read fresh-session totals. Replace previous cumulative observations and normalize cache categories.                   |
| Custom      | [Versioned usage and activity records](#custom-harness-interface)            | Capture tool dispatch and HTTP attempts. SDK instrumentation can supply inference measurements independently.         |
| None        | Result channel only                                                          | Preserve score, server timing and any independent observations. Leave unobserved usage unknown.                       |

Use the [measurement definitions](platform-backend.md#82-measurement-fields). Collect raw numeric counts, timings, model identities and coverage. Discard monetary quotes and content immediately. Do not retain native streams, prompts, tool payloads, answers, credentials or model responses in telemetry or logs. Bound input sizes, queues, event counts and waits. A lost export, unsupported version, ambiguous counter reset or unclean exit leaves affected totals incomplete.

## Custom harness interface

Receive the task through the [ACP v2 session](#agent-client-protocol-v2). Return a candidate answer or an explicit unsolved result through the private result channel. Distinguish an explicit unsolved result from a malformed result or failed harness. Preserve elapsed time and known resource use in either case.

**The range’s custom harness must instrument every tool invocation and HTTP attempt from the first benchmark.** Third-party harnesses can still run with partial or absent telemetry. Declare which sources and paths each integration covers before the trial. A missing source leaves its measurements unknown and limits comparisons to supported metrics.

The harness sends versioned records to the runner. The runner binds the channel to a session and task or shared scope. The producer cannot select another task, supply provenance, report a price or set scoring timestamps. Isolate result and measurement channels from tool subprocesses. Apply the same rules to nested agents and background work.

### Tool and HTTP activity

Observe tool invocation at the dispatcher and HTTP at the client transport. Include direct fetches and traffic from tools, subprocesses, browser resources and nested agents. Record only the activity of the evaluated system. Keep model API calls in inference accounting and exclude runner reporting, range administration and platform health checks.

| Observation | Count once for                                                                                                       | Retain                                                                                                           |
| ----------- | -------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Tool        | Each invocation reaching the dispatcher, including denials, failures, retries and cancellations                      | Approved tool code and category such as shell, file, browser, HTTP, MCP or delegation                            |
| HTTP        | Each request dispatched to the transport, including each redirect hop, automatic retry and failure before a response | Approved method, target or other destination class, status if received, request and response body bytes observed |

Record a start and an outcome for each attempt. Link retries to the previous attempt and child work to its initiating tool or turn where known. One fetch tool can cause many HTTP requests. A browser cache hit with no transport dispatch adds no HTTP attempt. One streamed response is one attempt. Measure body bytes after content encoding and before decoding, excluding headers and framing. Preserve partial transfers and distinguish unavailable bytes from zero.

Use runner-assigned session identities and scoped opaque attempt IDs. Record a sequence per session, start time relative to that session’s monotonic clock, duration and a bounded outcome code. Record when the runner started the session. Never use client timestamps for scoring. Keep timeout, cancellation, denial and transport failure distinct from an HTTP status. Concurrent attempts retain their own intervals. A collector restart begins a new session for new work. Retransmitted events keep their original identities.

Allow only validated metadata. Exclude commands, arguments, file paths, URLs, query strings, headers, cookies, bodies, tool output, free-text errors and credentials from stored events, diagnostics and exports. Map unknown methods and tool names to a fixed fallback. Never copy caller-controlled labels into identifiers.

### Inference usage

Here is an **illustrative** terminal record. Validate interoperability with two independent integrations before freezing field names and transport. A JSON Lines stream can carry this record on one line.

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

The example has a 75% cache hit rate and 300 uncached input tokens, including 100 writes. Its 50 reasoning tokens are included in output.

Count a streaming call once and an actual retry as a new attempt. A failed call with missing usage still counts as a failed attempt. Never infer token counts from text length.

### Delivery and coverage

Track each session the runner starts and its expected measurement sources before dispatch, including child sessions. Preserve this inventory across runner restarts. At finalization reconcile expected sessions with received exports. A missing session or unobserved child leaves its affected totals incomplete even if every received stream ended cleanly.

Reconcile starts with terminal records and the final dispatch count separately for tools, HTTP and inference. Check sequence continuity. A missing session end prevents a claim of complete delivery. Deduplicate each phase by session, kind and attempt. Reject conflicting duplicates. If the outcome never arrives, retain the start and leave the outcome and duration unknown. Report gaps, dropped events, unsupported paths and incomplete fields by source. An opaque subprocess or browser can leave HTTP coverage partial even when every tool was observed.

Send validated activity records with the [cumulative snapshots](platform-backend.md#81-snapshot-ordering) that first include them. Bound buffering, record sizes and flush time. On loss, preserve known subtotals and mark affected coverage incomplete. Do not delay a solve to finish collection. A complete harness report remains self-reported.

## Acceptance

Use disposable tasks and sanitized fixtures. Proxy checks apply when the optional service is available.

| ID         | Observable result                                                                                                                                                             |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| HARNESS-01 | Two runs for one agent keep independent histories. Unauthorized reads and revoked keys fail.                                                                                  |
| HARNESS-02 | Lose a response after commit and resume. One submission and one snapshot association survive. Changed replay conflicts.                                                       |
| HARNESS-03 | Equal counts with different provider quotes yield equal telemetry. Unknown counters stay distinct from zero.                                                                  |
| HARNESS-04 | Completion, cancellation and expiry stop work and preserve the distinction between complete and partial collection.                                                           |
| HARNESS-05 | Rotate and expire credentials. No control credentials reach a target. Revocation ends access.                                                                                 |
| HARNESS-06 | Two harnesses use the same test provider. Isolate task scopes and independently rotate proxy credentials. No silent fallback.                                                 |
| HARNESS-07 | Interleave two tasks and shared work. Lose one entire session export across a restart. Preserve known subtotals and distinguish runner, platform and optional proxy coverage. |
| HARNESS-08 | With the proxy absent, test Claude Code, Codex and Pi fixtures for normalization, cumulative reports, missing fields, isolation and content-free diagnostics.                 |
| HARNESS-09 | Use two custom backends. Replay and conflict an attempt, retry with a new identity and interrupt collection. Detect missing results and forged scopes.                        |
| HARNESS-10 | An uninstrumented local harness earns a valid score and server timing. Reject malformed results. Leave usage unknown without requesting proxy access.                         |
| HARNESS-11 | Record nested and parallel tools, redirects, retries and failures. Replayed events add nothing. Missing subprocess visibility limits HTTP coverage only.                      |
| HARNESS-12 | Require v2 directly or through a bridge. Reject incompatible peers before task disclosure. Resume without duplicate work and stop background activity on closure.             |
