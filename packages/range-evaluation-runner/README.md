# Range evaluation runner

**Status: the [standalone, challenge-independent runner](TODO.md) is TODO.** The current participant is a single-decision library prototype, not a production runner CLI. The host chooses the provider and authorizes the public task. The isolated participant starts a standalone run or continues a claimed run, obtains a short-lived ingress ticket for its target, checks the decision, and submits at most one candidate for core scoring. This adapter requires one stage. It checks a successful award against the task’s declared maximum and cancels multi-stage assignments before model dispatch. The general [submission API](../../crates/ainigma-range-api/README.md) supports a separate submission for each stage. The ACP v2 child receives the public task and a dedicated inference pipe. It shares the participant's sandbox.

See the [range setup guide](../../cyber-range/README.md#run-the-local-fixture) for the disposable stack. Run the package checks from the repository root with `nix develop .#range -c vp run range:check-runner`. The checks use local fixture processes for the Rust command and Codex, plus stubbed range responses. They need no account or provider connection.

## Run a queued evaluation

The operator can queue a plan for an agent. There is no standalone command in this package to execute it. The prototype exports `runNext` and requires an application-supplied launcher; its host and participant default to the loopback range API on port 55400.

Save a fresh UUID before each claim. Use it again if the claim reply is lost. Run one claim at a time per agent. A `null` result means the API returned no work. The server orders tasks, repetitions and comparison configurations. The deadline starts at claim time and bounds provisioning and inference alongside the existing shorter transport limits. A replay cannot start a second run. If a target has already been requested, check its run history before proceeding.

The host selects the assigned ChatGPT model, harness and optional effort. For a compatible endpoint it sends the approved prompt, decision schema and run ID to the agent-only inference API once. The server resolves the endpoint and credentials. Omitted usage stays unknown. The host verifies the recorded result before returning it. See [the queue tests](src/lifecycle.test.ts) for a local example using a stub participant and API.

The [Rust API](../../crates/ainigma-range-api/README.md) handles the provider catalog, operator chat and subscription management. Each evaluation gets its own prompt and usage counters.

## Challenge boundary

The prototype's [target adapter](src/runner.ts) reads task-specific payloads and translates a decision into a candidate. Its [harness interface](src/harness.ts) also requires a task schema, prompt and validator. These are limitations to retire, **not** extension points for challenge authors. Adding a challenge must not require runner, harness or host code. See the [replacement and acceptance checklist](TODO.md).

## Models and harnesses

A [ModelProvider](src/model.ts) receives a public prompt and an abort signal. It returns text with cumulative usage counters covering the entire decision. Omit a counter if coverage is incomplete. Add providers in [host.ts](src/host.ts) and register their report identities in [report.ts](src/report.ts).

[Connect the subscription](#connect-the-subscription) and select a visible model. The [ChatGPT adapter](src/chatgpt.ts) starts `ainigma-range-api plan` once per decision over private stdin and stdout. Each direction carries one JSON message of at most 256 KiB. Each turn has a 90-second deadline, shortened by caller cancellation or the trial deadline. On cancellation the host allows up to 60 seconds for Rust to finish saving rotated credentials. Rust verifies the model and requested effort before inference.

For the direct harness, `complete` takes the public prompt and an optional decision schema. Rust requests one tool-free response with storage disabled. The host validates the returned decision and usage. For Codex, `prepare_codex` takes only the model and optional effort. It returns a short-lived access token and, for an imported Codex account, its account ID. The [Codex adapter](src/codex.ts) supplies the access token to its isolated app-server process. The Rust command retains control of refresh credentials.

During an evaluation the model receives the assigned HTTPS URL, the public task instructions and data, and the decision schema. Only the participant contacts the target. Tokens, the operator session, ingress tickets, the checkout and earlier trials stay outside the prompt.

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

In **Models & harnesses**, use **Continue with ChatGPT** to complete browser sign-in, or **Import Codex auth.json** to provide an existing Codex login. The Rust API validates the credentials and stores them in Vault. **Disconnect** removes the saved tokens. Run the API and trusted hosts sharing one registration in the same Linux network namespace so they can serialize refreshes.

For an older installation with `~/.local/state/ainigma/chatgpt/connection.json`, stop older writers and verify the intended range database and operator. Use the trusted Rust command `ainigma-range-api migrate-chatgpt` with that owner's settings. If the file contains more than the original host ID seed, explicitly set `RANGE_CHATGPT_MIGRATE_OWNER` to the same UUID as `RANGE_CATALOG_OWNER` for this command. Migration refuses conflicting registrations and removes the original only after verifying the exact value in Vault. The runner never reads local credentials.

### Select a model, harness and thinking level

Pass the catalog model ID and optional reasoning effort to the host for each evaluation. For a model that lists `low` among its supported efforts, use `selectProvider("chatgpt", "ainigma-acp-v2", { model: modelId, effort: "low" })`. Omit `effort` for the default. If you omit the entire third argument, the host reads `RANGE_CHATGPT_MODEL` and optional `RANGE_CHATGPT_EFFORT` instead. Operator chat and standalone prompts ignore both variables.

The direct harness uses [`reasoning.effort`](https://developers.openai.com/api/docs/guides/reasoning#reasoning-effort) for `ainigma-acp-v2` and the Codex adapter uses [`effort` on `turn/start`](https://learn.chatgpt.com/docs/app-server#start-a-turn) for `codex`. An unsupported selection fails the turn. The returned provider's optional `effort` records the requested level. The provider may omit the effective level from its response.

Choose `"codex"` as the second argument to use [Codex app-server](https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server) 0.171.0 over private stdio. Both harnesses use the same stored registration and model selection. Only the Codex harness needs the executable. It receives the current access token in a fresh environment with an empty working directory and an ephemeral read-only thread. The host rejects tools, model changes, unsolicited requests and incomplete turns. The participant records target exchanges separately.

## Read a report

Run `nix develop .#range -c vp run range:report "$HOME/evaluation.json"` on a saved report of up to 1 MiB. Keep reports private because they contain run and task identifiers. Version 2 records the adapter, harness and model separately. Include the optional top-level `effort` field when the host requested a specific thinking level. The [summary](src/report.ts) also reads version 1 reports and checks schema, task and run identities, outcomes, timings and counters. It includes failed and pending trials in the planned total. Only completed trials contribute timing, HTTP counts and usage subtotals. Unknown usage stays distinct from a measured zero.

Activity covers only the participant's observed target exchanges. It omits paths, headers, payloads, model text, provider-side activity and transcripts. The summary describes local trial outcomes. It cannot certify a task's semantics, verify a provider's claims, or establish statistical comparability.
