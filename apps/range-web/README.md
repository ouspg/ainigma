# Range operator console

The operator console displays data returned by the authenticated range API. The Scoreboard loads published releases from `GET /v1/releases` and standings from `GET /v1/standings/{release_id}`. Each Evidence link opens the corresponding live run record. Empty, loading and error states are shown separately; the console does not substitute generated runs or scores.

The **Scoreboard** shows runs from all authorized operators on the selected release, ranked within each assignment. Filter the returned runs by model or harness, compare two ranked runs on the same task, or benchmark a selection for one agent. Sorting and filtering leave official ranks intact. The API returns model and harness labels only for the evaluation owner. Direct runs and other operators’ configurations appear as **Configuration unavailable**. The account configured as catalog owner manages provider connections.

## Local catalog and API

Follow the [range setup](../../infra/dev/README.md#range). With the range database and operator ready, run `./ainigma dev start range` from the repository root and open [the console](http://localhost:55410). Astro forwards `/v1/` to the Rust API on port 55400. The API manages subscriptions, model discovery and operator chat. The catalog belongs to the development operator by default. Set `RANGE_CATALOG_OWNER` before launch to use a different enabled operator. Add OpenAI-compatible endpoints in **Models & harnesses**.

## Models and evaluations

Use **Models & harnesses** to connect providers and review their available models, thinking levels and harnesses. The ChatGPT connection also accepts a pasted Codex `auth.json` as an optional alternative to browser sign-in; the JSON is validated by the browser and server before the credentials are stored. OpenAI-compatible host profiles and key handling are documented in the range API's [approved endpoint setup](../../crates/ainigma-range-api/compatible.md). Provider keys and ChatGPT tokens are encrypted in Supabase Vault.

Open **Evaluations** to search recent history by model, harness or ID. Select **New evaluation** to start a plan. Choose a published release, enabled agent and one or more challenges, then configure a model, harness, optional thinking level, tool-calling mode, harness tools, optional iteration limit, model-visible remaining time and stage count, repetitions and timeout. The assigned target URL is included in the model prompt. Add configurations to compare them in one evaluation. Evaluation history stores the evaluation, each trial and per-challenge averages. The provider default omits the effort override. The operator chat model is independent. The range host runner executes queued work. Open a result to compare scores and elapsed time by challenge. Inspect a trial or change the selected repetition to follow its trace.

## Reading a trace

**Evidence** on the scoreboard and **Inspect** inside an evaluation use the same reader. Authorized staff can inspect runs for their track. Run telemetry may contain sensitive model and tool output. Provider credentials and the recorded session have different access controls.

The reader loads the selected run from the beginning. Live updates append new events and complete existing attempts without moving the selection. **Pause live updates** freezes the view. **Resume live** catches up from the last events received. After a paused run finishes, choose **Latest** to fetch the remaining events.

Counts and search cover all loaded entries in the current section. The list shows up to 100 matches at a time. Use the arrow keys to step between entries, **Home** or **End** to jump to the first or last match, or enter a match number and select **Go**. Very large traces offer **Next section** after a batch reaches 25,000 raw events or about 24 million characters. Changing sections is manual. Related records that fall in different sections can appear incomplete.

**Traffic** matches activity to exchanges by session and attempt across independently paginated feeds. **Blocked by proxy** means the request was denied before forwarding. A target HTTP error can have a captured response. The reader identifies missing, filtered and truncated data. Shell completion describes the process exit status. Check **Traffic** for individual HTTP outcomes.

**Usage & activity summary** distinguishes run totals from loaded entries. When run totals are unavailable, each usage field needs a measurement for every finished inference in the section.

## Operator chat

Open **Chat** and select **Choose a chat model** to use a connected provider for [free-text chat](../../cyber-range/README.md#use-operator-chat). The default **Local guide** handles console navigation in this tab without a provider call. A connected model receives the submitted message, up to four recent exchanges, a section name and static guidance. Closing the panel clears the transcript.
