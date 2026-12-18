# Range operator console

The operator console displays data returned by the authenticated range API. The Scoreboard loads published releases from `GET /v1/releases` and standings from `GET /v1/standings/{release_id}`. Each Evidence link opens the corresponding live run record. Empty, loading and error states are shown separately; the console does not substitute generated runs or scores.

Scoreboard and Live standings identify each trial by the model and harness recorded when its evaluation was created. The standings API includes those two fields in `configuration` for the evaluation owner. Direct runs and trials belonging to another operator show **Unavailable**. Agent identities still control runner access and benchmark selection.

## Local catalog and API

Follow the [range setup](../../infra/dev/README.md#range). With the range database and operator ready, run `./ainigma dev start range` from the repository root and open [the console](http://localhost:55410). Astro forwards `/v1/` to the Rust API on port 55400. The API manages subscriptions, model discovery and operator chat. The catalog belongs to the development operator by default. Set `RANGE_CATALOG_OWNER` before launch to use a different enabled operator. Add OpenAI-compatible endpoints in **Models & harnesses**.

## Models and evaluations

Use **Models & harnesses** to connect providers and review their available models, thinking levels and harnesses. The ChatGPT connection also accepts a pasted Codex `auth.json` as an optional alternative to browser sign-in; the JSON is validated by the browser and server before the credentials are stored. OpenAI-compatible host profiles and key handling are documented in the range API's [approved endpoint setup](../../crates/ainigma-range-api/compatible.md). Provider keys and ChatGPT tokens are encrypted in Supabase Vault.

Create and start work from **Evaluations**. Choose a published release, enabled agent and one or more challenges, then configure a model, harness, optional thinking level, tool-calling mode, harness tools, optional iteration limit, model-visible remaining time and stage count, repetitions and timeout. The assigned target URL is included in the model prompt. Add configurations to compare them in one evaluation. Evaluation history stores the evaluation, each trial and per-challenge averages. The provider default omits the effort override. The operator chat model is independent. The trusted range host runner executes queued work; evaluation details follow active work and show the recorded stream and telemetry.

## Operator chat

Open **Chat** and select **Choose a chat model** to use a connected provider for [free-text chat](../../cyber-range/README.md#use-operator-chat). The default **Local guide** handles console navigation in this tab without a provider call. A connected model receives the submitted message, up to four recent exchanges, a section name and static guidance. Closing the panel clears the transcript.
