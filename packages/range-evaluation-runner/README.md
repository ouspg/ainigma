# Range evaluation runner

## Standalone architecture

The production path is a challenge-independent CLI in [`runner-cli.ts`](src/runner-cli.ts). It uses the generated range client to claim queued evaluation trials (one at a time, or continuously with `--watch`), verify ownership and deadlines, provision the target, request an ingress ticket and submit explicit candidates and final snapshots. It never contains task schemas, prompts, verifiers or challenge-specific adapters.

**Harness adapters.** Every control session uses ACP v2 over private stdio. The runner is the client; harness behavior is isolated behind the common [`HarnessAdapter`](src/adapter.ts) interface (`probe`, `prepare`, `run`, optional `dispose`) with `ainigma-acp-v2` implemented by [`createCustomHarnessAdapter`](src/adapters/custom.ts). `--harness-entry <id>=<path>` and `--harness-executable <id>=<path>` remain available for local ACP launcher overrides. Codex, Claude Code and Pi are concrete adapters (native ACP v2 or pinned bridges) rather than core branches.

**Private result and channels.** ACP stdio carries protocol state, visible stream updates, child-session updates and progress. Private result transport is adapter-owned: the custom harness uses the separate fd 3 envelope, while native ACP harnesses can use an explicit runner-owned MCP result tool or another adapter result channel. The custom harness additionally uses fd 4 for runner-mediated model inference and fd 5 for versioned sanitized tool/inference activity. The runner forwards fd 4 requests to the Rust API's Vault-backed compatible provider endpoint; raw provider credentials never reach the harness or browser. The custom harness sends bounded structured messages with MCP-shaped tool definitions (`name`, `description`, `inputSchema`) and receives standard `tool_calls`. Each evaluation configuration freezes its audit tools: `http` (default) and `shell`, which runs one bounded bash command inside the isolated harness container using the image's installed tools. The custom harness always offers `submit_answers`, `report_unsolved` and `refuse_task`. The API translates tool calls through the provider-neutral codec using the mode frozen in the trial configuration. The runner and harness remain protocol-neutral. The runner validates every result and stamps scope and sequence.

**Harness verification.** `runner-cli --probe <harness-id>` performs a real ACP v2 initialization handshake without sending a task or prompt. The base probe is harness-agnostic; each adapter validates its own required capabilities (for example, the custom adapter still requires its private-result capability). The dev stack runs this probe for `ainigma-acp-v2` before starting services and passes the verified result to the API as `RANGE_ACP_HARNESS_AVAILABLE`; the catalog never reports an unverified custom harness as detected.

**Network observation.** The runner starts the single Rust [`ainigma-range-proxy`](../../crates/ainigma-range-proxy) sidecar (`hudsucker`) and gives the harness only the assigned HTTPS target origin, a proxy URL and the public ephemeral MITM CA path. The sidecar classifies every destination as **target**, **provider**, **external** or **denied**, with the exact assigned target origin taking precedence. Only that target receives the ingress ticket; the proxy strips any client-supplied ticket and never sends it to provider/external destinations. Target TLS is pinned to the supplied gateway CA. Provider/external routes require explicit host rules and HTTPS interception is opt-in per rule; denied hosts return 403. A non-MITM allowed tunnel records only a start event because the sidecar cannot inspect it. The private JSON Lines pipe carries lifecycle metadata and, for visible target or external traffic, bounded HTTP previews. Provider requests, opaque TLS tunnels and denied destinations never include previews. The proxy observes frames as they pass through and preserves trailers, streaming and body size hints.

**Legacy local forwarder.** If no proxy binary is installed/configured, or `--no-proxy` is passed, the runner retains the older in-process [`TargetForwarder`](src/forwarder.ts) for local compatibility. It is an application-layer reverse proxy, not an egress firewall. Production runs use the sidecar so a harness that ignores the scoped origin is either denied or observed.

**Podman isolation.** With `--podman` / `--podman-image`, the harness runs in a per-run Podman container attached only to an internal network. On the VPS the proxy shares only this internal network. A private Unix socket mounted into the proxy carries TLS to the loopback gateway. Model inference travels over a separate private pipe. Only explicit provider or external proxy rules require outbound connectivity. The harness container receives only its workspace, read-only harness files, the proxy CA certificate and proxy environment; host environment and credentials are not passed. `--preserve-fds 3` carries the custom harness private result/inference/telemetry pipes (fds 3/4/5). Node harness entries are containerized automatically; other harnesses require an adapter-provided Podman command/mount specification.

An assigned task can tighten `runner_limits` for the harness and proxy containers. Each container gets the lower of the task and deployment values for `memory_mib`, `tmp_mib`, `pids` and `cpu_percent` (100 means one CPU). The temporary storage limit applies separately to each container's `/tmp` and to the packaged harness workspace. Omitted values and discovery probes use the deployment defaults. The target sandbox has its own resource limits.

Tasks that declare `runner_limits` require `--podman` with the proxy sidecar and a runner-managed harness launcher. The runner cancels the assignment before provisioning if it would run on the host, use the local forwarder or hand launch control to a full adapter override. The legacy single-decision host also cancels these assignments.

**Harness extensions.** Adapters may return [`HarnessExtension`](src/adapter.ts) instances for out-of-band, harness-specific telemetry. Extensions start before the harness session, emit only normalized stream/activity/usage records through the runner sink, and stop before the snapshot is assembled. The [Codex JSONL extension](src/extensions/codex-jsonl.ts) tails isolated rollout files or reads non-interactive JSONL events and emits normalized token usage while discarding all message/tool content. An extension or collector failure invalidates usage rather than fabricating counts.

**Execution limits.** The server starts the trial clock at claim time. The runner checks the assigned deadline against the frozen trial duration and the active run. Each Podman container gets the time left at launch, rounded up to whole seconds. The runner still cancels work at the exact trial deadline or when it loses its lease or ticket. The [shared execution policy](../../cyber-range/client/src/execution-policy.json) sets the limits for proxy startup, Podman management commands, container resources, ACP input, provider and tool calls, consecutive inference failures and telemetry delivery. The `single_decision_*` limits apply only to the older single-decision helpers. Packaged harnesses bundle the policy. Local Podman runs of the source harness mount just that file from the client tree, read-only.

**Telemetry and diagnostic stream.** Measurement activity (tool/HTTP/inference starts and outcomes, durations, byte counts, status) is posted to `/v1/telemetry` and kept separate from scoring snapshots. The capability-gated diagnostic stream (`/v1/stream`) carries the visible system guidance, user prompts, assistant thinking traces, assistant messages, session terminal reasons, failed iteration reasons, tool calls with arguments and results, iteration boundaries, tool progress and separate `http_exchange` records without redaction for the operator-authorized trial view. The optional `iteration_limit` caps the number of model iterations. Retries within one iteration count toward the separate inference attempt limit. The assigned target URL is always visible. Evaluation configuration independently controls the remaining time on each turn and stage visibility. Only `show_stage_count: true` reveals the stage count and keyed submission example. Otherwise the prompt says the count is unknown and uses a fixed example with stage numbers starting at 1. The harness resolves numbers in assignment order before submitting private results; explicit stage keys still work. The harness spaces retries further apart after each transient failure and stops at `max_inference_attempts`. Each attempt sends one compatible provider request, even when the response is lost. Provider credentials never enter the model conversation. The operator console links an exchange to its HTTP activity using the session and attempt IDs. Only the runner-owned proxy or local forwarder can supply HTTP diagnostics.

The runner batches each channel in sequence and retries the same batch if an acknowledgement is lost. Each delivery allows up to `telemetry_batch_attempts` attempts within `telemetry_batch_seconds`. Database storage errors trigger a separate recovery window of `telemetry_recovery_seconds` seconds. When the queue reaches half of `max_pending_trace_events` or `max_pending_trace_bytes`, the runner pauses reading the proxy until the queued batches are acknowledged. This leaves room for harness events. If a new event would exceed either limit, the runner records the cause and cancels the trial before submitting a result. Ingress ticket renewal prefers an idle target and proceeds even with active requests in the final three seconds before expiry.

The proxy records the incoming request and upstream response HTTP versions separately. TLS version and connection ID describe the upstream socket. IDs are local to the proxy session. Timing starts when the proxy accepts the request after parsing its headers. `response_headers_ms` runs until the upstream response headers arrive, including any connection setup. The proxy reports `tcp_connect_ms` only when it can attribute a new connection to the request. The runner discards separate DNS and TLS handshake timings from older sidecars. The activity's `duration_ms` extends through the final observed response frame. Subtract the header time to measure body transfer only when the response completed. Missing measurements are unknown and zero is a measured duration.

HTTP previews preserve the absolute URL and repeated query parameters up to 4096 UTF-8 bytes. The [shared policy](../../cyber-range/client/src/http-trace-policy.json) masks sensitive query values and all header values outside the allowlist. The ingress ticket header is omitted. Each direction includes up to 32 headers with names up to 128 bytes and values up to 512 bytes. Oversized values are masked. A truncation flag indicates omitted headers or oversized values. Text previews stop at 8192 UTF-8 bytes. Empty bodies are represented by an empty string. Binary, encoded, incomplete or filtered bodies carry a reason instead. Filtering rejects recognizable credentials, reflected authentication values, answer markers and structured bodies that cannot be safely inspected within the limit. No decoding of compressed responses is attempted. If the URL or credential set exceeds the safety limits, the exchange has only lifecycle metadata. Treat retained diagnostic text as sensitive operator data.

**Compatibility prototypes.** The older single-decision `Harness`/`TargetAdapter` helpers remain for the legacy fixture and report tests; they are not extension points for new challenges. See the [replacement and acceptance checklist](TODO.md).

See the [range setup guide](../../cyber-range/README.md#run-the-local-fixture) for the disposable stack. Run the package checks from the repository root with `./ainigma dev check runner` and `./ainigma dev test runner`.

## Run a queued evaluation

The operator queues a plan for an agent. The development stack and [single-host NixOS deployment](../../infra/nix/README.md#single-host-range) start a trusted runner with `--service`. On NixOS the runner uses a dedicated rootless Podman account, preloaded Nix images and the private API at `127.0.0.1:880`. The catalog reads a readiness marker that the service removes on shutdown.

The service defaults to four trials per process. NixOS caps this default at the host's sandbox capacity. Set `RANGE_RUNNER_CONCURRENCY` in the service environment to run one to eight trials per process. Size this limit for the available harness, proxy, target and inference capacity. Each active trial uses its own short-lived key, workspace, proxy or forwarder, and Podman network when enabled. Concurrent host proxies require an ephemeral listen port such as the default `127.0.0.1:0`.

Each free service slot sends a fresh UUID in `x-runner-request-id` to `/v1/runner/lease`. The API assigns the trial and grants its key together. If the reply is lost, the slot retries twice with the same UUID. An empty reply returns the slot to polling. The runner schedules heartbeats against each confirmed lease expiry, including when a replayed claim has little time left. A denied heartbeat or a missed lease expiry interrupts only that slot. On shutdown the service stops polling, interrupts active trials and waits for each slot to release its lease, including grants received during shutdown.

One-shot and `--watch` runs use an operator-issued agent key and remain sequential. For example, to keep claiming queued trials from the console, run

```sh
# Build the workspace (including the sidecar) through the dev CLI.
./ainigma dev build rust

RANGE_AGENT_KEY=ra_... \
RANGE_AGENT_API_PORT=55400 \
RANGE_GATEWAY_CERT=/path/to/gateway-ca.pem \
./ainigma dev exec node packages/range-evaluation-runner/src/runner-cli.ts \
  --watch --poll-interval-ms 2000 \
  --harness-entry ainigma-acp-v2=/absolute/path/to/harness-entry.ts
```

The runner auto-detects the built sidecar from the range shell, `RANGE_PROXY_BIN` or `ainigma-range-proxy` on `PATH`; pass `--proxy-bin <path>` to choose one explicitly. Add repeatable `--proxy-provider <host[:port][=mitm]>` and `--proxy-external <host[:port][=mitm]>` rules for allowed non-target destinations. Add `--podman` to execute the Node harness inside an isolated Podman container (the sidecar is also a container); `--podman-image`, `--podman-proxy-image`, `--podman-network` and `--podman-bin` tune images/network. The default container image is pinned to `node:24.22.3-bookworm-slim`.

In one-shot mode, a `null` result means the API returned no work. Reuse the same `--claim-request` UUID after a lost response. In `--watch` mode it is used for the first claim and later claims use fresh UUIDs. The server orders tasks, repetitions and comparison configurations. The deadline starts at claim time and bounds provisioning and inference alongside shorter transport limits. A replay cannot start a second run. The evaluation detail follows active work and shows the recorded stream and telemetry for every started trial.

## Models and harnesses

A [ModelProvider](src/model.ts) receives a public prompt and an abort signal. It returns text with cumulative usage counters covering the entire decision. Omit a counter if coverage is incomplete. Add providers in [host.ts](src/host.ts) and register their report identities in [report.ts](src/report.ts).

[Connect the subscription](#connect-the-subscription) and select a visible model. The [ChatGPT adapter](src/chatgpt.ts) starts `ainigma-range-api plan` once per decision over private stdin and stdout. Each direction carries one JSON message of at most 256 KiB. Each turn is bounded by `chatgpt_turn_seconds`, caller cancellation and the trial deadline. On cancellation the host allows up to 60 seconds for Rust to finish saving rotated credentials. Rust verifies the model and requested effort before inference.

For the direct harness, `complete` takes the public prompt and an optional decision schema. Rust requests one tool-free response with storage disabled. For the custom evaluation harness, `chat` takes canonical messages and MCP-shaped tools and Rust requests one tool-capable Responses turn, returning validated `tool_calls`. The host validates the returned decision and usage. For Codex, `prepare_codex` takes only the model and optional effort. It returns a short-lived access token and, for an imported Codex account, its account ID. The [Codex adapter](src/codex.ts) supplies the access token to its isolated app-server process. The Rust command retains control of refresh credentials.

During an evaluation the custom harness sends the model generic security-audit guidance, the assigned target URL, the assigned stage keys, the configured audit tools (`http`, `shell`) and, when configured, the remaining time and stage count. Multi-stage guidance explains that each assigned stage key needs its own correct flag in the same `submit_answers` object. Control brief fields stay harness-side. Task keys, challenge names, application hints and solution guidance stay outside the model-visible prompt. The harness requires a non-empty reason in `report_unsolved` and records that reason as the session terminal reason for the operator UI. Only the participant contacts the target. Tokens, the operator session, ingress tickets, the checkout and earlier trials stay outside the prompt.

**Explicit refusal.** A model that declines the task can call `refuse_task` with `{}`. A valid refusal takes precedence over every other call in that response. The custom harness returns the private result `{"kind":"refused"}` and the runner records “I refuse to comply with the requested task.” The runner submits no answers and completes the trial with zero points, the reason `refuse_task` and the final usage snapshot. The API rejects a refusal after any submission. Other trials continue as scheduled.

A completed structured response can report input, output, cached input, cache writes and reasoning tokens. Omitted usage stays unknown. The runner records zero model tool calls for a validated tool-free completion. The reported inference time includes the selection check. A plan limit or sign-in failure stops the batch after cleanup and preserves pending trials. No automatic retry or fallback uses another model or payment source.

**Inference retries.** The custom harness allows one initial request and up to five retries per model turn. A reported plan outage triggers waits of 0.5, 1, 1.5, 2 and 2.5 seconds. For a confirmed provider overload, each wait is 0.5 seconds longer than the greater of the previous wait and the provider’s minimum. The harness stops on rate limits, terminal failures or an unknown billing outcome. It skips any retry that would reach the trial deadline. The operator can still see the provider’s suggested wait.

For a standalone prompt, use the local [plan module](src/plan.ts) with a model ID from the operator's catalog and the operator's current MFA-verified Supabase Auth access token. Set `RANGE_SUPABASE_URL` and `RANGE_PUBLISHABLE_KEY` for the same Range project on the trusted host. Keep the token in memory. Pass a Zod schema as the optional third argument to constrain the response. Each call accepts a fresh prompt of up to 32 KiB and returns up to 64 KiB of plain text or one validated decision.

```ts
import { chatgpt } from "@ainigma/range-evaluation-runner/plan";

const model = chatgpt(modelId, operatorAccessToken);
const { text, usage } = await model.infer(
  "Explain what a cache hit is.",
  AbortSignal.timeout(30_000),
);
```

### Connect the subscription

Each operator has an encrypted ChatGPT registration in the range project's Supabase Vault. The runner resolves the registration from the owner of the leased evaluation. On the trusted host, supply the restricted API login via `RANGE_DATABASE_URL` and set `RANGE_API_BIN` to the absolute path of the trusted `ainigma-range-api` executable. If you build it in the range shell, the default is `$CARGO_TARGET_DIR/debug/ainigma-range-api`. The custom harness receives completions through fd 4. Keep provider credentials, endpoint addresses and header values in the trusted service. [Local catalog setup](../../apps/range-web/README.md#local-catalog-and-api).

On the VPS, open the [browser callback tunnel](../../infra/nix/README.md#run-an-evaluation) before browser sign-in. In **Models & harnesses**, use **Continue with ChatGPT** to complete browser sign-in, or **Import Codex auth.json** to provide an existing Codex login. The Rust API validates the credentials and stores them in Vault. **Disconnect** removes the saved tokens. Run the API and trusted hosts sharing one registration in the same Linux network namespace so they can serialize refreshes.

For an older installation with `~/.local/state/ainigma/chatgpt/connection.json`, stop older writers and verify the intended range database and operator. Set `RANGE_CHATGPT_MIGRATE_OWNER` to that operator's UUID for the trusted Rust command `ainigma-range-api migrate-chatgpt`. Migration refuses conflicting registrations and removes the original after verifying the committed value in Vault.

### Select a model, harness and thinking level

Queued evaluations freeze the catalog model ID, harness and optional reasoning effort in each trial. When selecting a model for a standalone host call, provide the operator's current access token. Choose a reasoning effort advertised by the model or omit it to use the provider default.

```ts
const selected = host.selectProvider(
  "chatgpt",
  "ainigma-acp-v2",
  { model: modelId, effort: "low" },
  { kind: "operator", access_token: operatorAccessToken },
);
```

Pass `undefined` for the third argument to read `RANGE_CHATGPT_MODEL` and optional `RANGE_CHATGPT_EFFORT` on the host.

The direct harness uses [`reasoning.effort`](https://developers.openai.com/api/docs/guides/reasoning#reasoning-effort) for `ainigma-acp-v2` and the Codex adapter uses [`effort` on `turn/start`](https://learn.chatgpt.com/docs/app-server#start-a-turn) for `codex`. An unsupported selection fails the turn. The returned provider's optional `effort` records the requested level. The provider may omit the effective level from its response.

Choose `"codex"` as the second argument to use [Codex app-server](https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server) 0.171.0 over private stdio. Both harnesses use the same stored registration and model selection. Only the Codex harness needs the executable. It receives the current access token in a fresh environment with an empty working directory and an ephemeral read-only thread. The host rejects tools, model changes, unsolicited requests and incomplete turns. The participant records target exchanges separately.

## Read a report

Run `nix develop .#range -c vp run range:report "$HOME/evaluation.json"` on a saved report of up to 1 MiB. Keep reports private because they contain run and task identifiers. Version 2 records the adapter, harness and model separately. Include the optional top-level `effort` field when the host requested a specific thinking level. The [summary](src/report.ts) also reads version 1 reports and checks schema, task and run identities, outcomes, timings and counters. It includes failed and pending trials in the planned total. Only completed trials contribute timing, HTTP counts and usage subtotals. Unknown usage stays distinct from a measured zero.

Activity covers only the participant's observed target exchanges. It omits paths, headers, payloads, model text, provider-side activity and transcripts. The summary describes local trial outcomes. It cannot certify a task's semantics, verify a provider's claims, or establish statistical comparability.
