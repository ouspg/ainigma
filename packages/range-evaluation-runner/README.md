# Range evaluation runner

**Status: the [standalone, challenge-independent runner](TODO.md) is TODO.** The current participant is a single-decision library prototype, not a production runner CLI. The host chooses the provider and authorizes the public task. The isolated participant starts a standalone run or continues a claimed run, obtains a short-lived ingress ticket for its target, checks the decision, and submits at most one candidate for core scoring. This adapter requires one stage. It checks a successful award against the task’s declared maximum and cancels multi-stage assignments before model dispatch. The general [submission API](../../crates/ainigma-range-api/README.md) supports a separate submission for each stage. The ACP v2 child receives the public task and a dedicated inference pipe. It shares the participant's sandbox.

See the [range setup guide](../../cyber-range/README.md#run-the-local-fixture) for the disposable stack. Run the package checks from the repository root with `nix develop .#range -c vp run range:check-runner`. The checks use local stubs for provider, Vault and range responses.

## Run a queued evaluation

The operator can queue a plan for an agent. There is no standalone command in this package to execute it. The prototype exports `runNext` and requires an application-supplied launcher; its host and participant default to the loopback range API on port 55400 (`RANGE_AGENT_API_PORT=55411` for the local web development console).

Save a fresh UUID before each claim. Use it again if the claim reply is lost. Run one claim at a time per agent. A `null` result means the API returned no work. The server orders tasks, repetitions and comparison configurations. The deadline starts at claim time and bounds provisioning and inference alongside the existing shorter transport limits. A replay cannot start a second run. If a target has already been requested, check its run history before proceeding.

The host selects the assigned ChatGPT model, harness and optional effort. For a compatible endpoint it sends the approved prompt, decision schema and run ID to the agent-only inference API once. The server resolves the endpoint and credentials. Omitted usage stays unknown. The host verifies the recorded result before returning it. See [the queue tests](src/lifecycle.test.ts) for a local example using a stub participant and API.

## Operator chat

Catalog discovery checks for the Codex executable on the host’s absolute PATH entries without starting it. Refresh the catalog after installing or removing it. Unavailable harnesses remain visible in the catalog and are excluded from new evaluations. The Codex adapter checks the protocol version when it starts.

Register each supported account or subscription in the [host provider registry](src/providers.ts) under a stable ID. Supply its display name, compatible harness IDs, bounded model discovery and a direct inference adapter accepting a model ID and response schema. Keep authentication in the adapter. Report unavailable discovery as a status with an empty model list and raise `ProviderLimit` for quota errors. The model picker uses the resulting catalog. A new model on a connected provider needs no UI changes.

[Operator chat](src/operator-chat.ts) accepts only a published provider and model, a request UUID and an approved intent with an allowlisted section enum. Each turn uses a fresh direct call with [static guidance](../../cyber-range/client/src/chat.ts) and one permitted tool name. The trusted console supplies all arguments and applies the effect locally. No URL, identifier, record-presence signal, dynamic page content, raw question, harness, evaluation prompt, conversation history or usage report crosses into chat. The host allows one active turn and twelve attempts per minute. Disconnecting cancels in-flight work.

## Challenge boundary

The prototype's [target adapter](src/runner.ts) reads task-specific payloads and translates a decision into a candidate. Its [harness interface](src/harness.ts) also requires a task schema, prompt and validator. These are limitations to retire, **not** extension points for challenge authors. Adding a challenge must not require runner, harness or host code. See the [replacement and acceptance checklist](TODO.md).

## Models and harnesses

A [ModelProvider](src/model.ts) receives a public prompt and an abort signal. It returns text with cumulative usage counters covering the entire decision. Omit a counter if coverage is incomplete. Add providers in [host.ts](src/host.ts) and register their report identities in [report.ts](src/report.ts).

The [`chatgpt` provider](src/chatgpt.ts) uses the [ChatGPT plan API](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) independently of Codex. [Connect the subscription](#connect-the-subscription) and select a visible model. The host verifies the selection with `GET /v1/models` before each decision. It sends a fresh streaming `POST /v1/responses` request with storage off and no tools or conversation history. During an evaluation the model receives the assigned HTTPS URL, the public task instructions and data, and the decision schema. Only the participant contacts the target. Tokens, the operator session, ingress tickets, the checkout and earlier trials stay outside the prompt.

A completed structured response can report input, output, cached input, cache writes and reasoning tokens. Omitted usage stays unknown. The runner records zero model tool calls for a validated tool-free completion. The reported inference time includes the selection check. A plan limit or sign-in failure stops the batch after cleanup and preserves pending trials. No automatic retry or fallback uses another model or payment source.

For a standalone prompt, use the local [plan module](src/plan.ts) with the model ID from the catalog. Pass a Zod schema as the optional second argument to constrain the response. Each call accepts a fresh prompt of up to 32 KiB and returns up to 64 KiB of plain text or one validated decision. The calling application owns the output and decides how to present it.

```ts
import { chatgpt } from "@ainigma/range-evaluation-runner/plan";

const model = chatgpt(modelId);
const { text, usage } = await model.infer(
  "Explain what a cache hit is.",
  AbortSignal.timeout(30_000),
);
```

### Connect the subscription

The [local catalog](../../apps/range-web/README.md#local-catalog-and-api), host and standalone plan module use the same encrypted ChatGPT registration in the range project's Supabase Vault. On the trusted host, supply the restricted API login via `RANGE_DATABASE_URL` and the enabled operator's UUID via `RANGE_CATALOG_OWNER`. Set `RANGE_API_BIN` to the absolute path of the trusted `ainigma-range-api` executable, or build it in the range shell and use the default `$CARGO_TARGET_DIR/debug/ainigma-range-api`. Keep these settings out of the participant launcher, browser and harness.

Run the catalog and any hosts sharing this registration under the same Linux account on one machine so they serialize refreshes of single-use tokens. The host calls `ainigma-range-api vault-chatgpt` over private pipes. Only published catalog metadata goes into the temporary catalog file. The host checks for concurrent changes before each update and fails closed on a conflict or an unavailable Vault. In **Models & harnesses**, connect ChatGPT and complete browser sign-in. Alternatively, paste a complete Codex `auth.json` into **Import Codex auth.json**; the host verifies the signed tokens, maps them to the same stored credential shape, and refreshes them through their recorded OAuth client. Disconnect removes the saved tokens and retains the installation and account binding for reconnection.

For an older installation with `~/.local/state/ainigma/chatgpt/connection.json`, stop older writers and verify the intended range database and operator first. Set `RANGE_CHATGPT_MIGRATE_OWNER` to the exact value of `RANGE_CATALOG_OWNER` for the first catalog start. Only an unmodified host ID file from the previous runner imports automatically. The host checks ownership, private permissions and registration consistency. It removes the original only after reading an exact match back from Vault. Unset the import variable after confirming the file is gone. If import fails, the host leaves the file in place and refuses to use it for inference. Resolve permission or destination conflicts before retrying. An existing, different Vault registration is never overwritten by the import.

### Select a model, harness and thinking level

Pass the catalog model ID and optional reasoning effort to the host for each evaluation. For a model that lists `low` among its supported efforts, use `selectProvider("chatgpt", "ainigma-acp-v2", { model: modelId, effort: "low" })`. Omit `effort` for the default. If you omit the entire third argument, the host reads `RANGE_CHATGPT_MODEL` and optional `RANGE_CHATGPT_EFFORT` instead. Operator chat and standalone prompts ignore both variables.

The host checks that the current model still advertises any requested effort before sending the prompt. It sends [`reasoning.effort`](https://developers.openai.com/api/docs/guides/reasoning#reasoning-effort) for `ainigma-acp-v2` and [`effort` on `turn/start`](https://learn.chatgpt.com/docs/app-server#start-a-turn) for `codex`. An unsupported selection fails the turn. The returned provider's optional `effort` records the requested level. The provider may omit the effective level from its response.

Choose `"codex"` as the second argument to use [Codex app-server](https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server) 0.171.0 over private stdio. Both harnesses use the same browser authorization and model selection. Only the Codex harness needs the executable. It receives the current access token in a fresh environment with an empty working directory and an ephemeral read-only thread. The host rejects tools, model changes, unsolicited requests and incomplete turns. The participant records target exchanges separately.

## Read a report

Run `nix develop .#range -c vp run range:report "$HOME/evaluation.json"` on a saved report of up to 1 MiB. Keep reports private because they contain run and task identifiers. Version 2 records the adapter, harness and model separately. Include the optional top-level `effort` field when the host requested a specific thinking level. The [summary](src/report.ts) also reads version 1 reports and checks schema, task and run identities, outcomes, timings and counters. It includes failed and pending trials in the planned total. Only completed trials contribute timing, HTTP counts and usage subtotals. Unknown usage stays distinct from a measured zero.

Activity covers only the participant's observed target exchanges. It omits paths, headers, payloads, model text, provider-side activity and transcripts. The summary describes local trial outcomes. It cannot certify a task's semantics, verify a provider's claims, or establish statistical comparability.
