# Range operator console

The operator console displays data returned by the authenticated range API. The Scoreboard loads published releases from `GET /v1/releases` and standings from `GET /v1/standings/{release_id}`. Each Evidence link opens the corresponding live run record. Empty, loading and error states are shown separately; the console does not substitute generated runs or scores.

The **Scoreboard** shows runs from Range operators on the selected release, ranked within each assignment. Filter by model, harness or thinking level, compare two ranked runs on the same task, or benchmark a selection for one agent. Official ranks stay fixed as you filter. Runs show the operator and estimated API cost when usage and saved pricing support it.

Each result has a color and a text label, including **Solved**, **Partially solved**, **Unsolved** and **Refused**. The thinking level shows the setting saved with the trial. **Provider default** means the operator left the level unspecified. Runs outside an evaluation show **Configuration unavailable**.

## Local catalog and API

Follow the [range setup](../../infra/dev/README.md#range). With the range database and operator ready, run `./ainigma dev start range` from the repository root and open the console at `http://localhost:55410`. Astro forwards `/v1/` to the Rust API on port 55400. Add OpenAI-compatible endpoints and subscriptions for your account in **Models & harnesses**.

## Models and evaluations

Use **Models & harnesses** to connect providers and review their available models, thinking levels and harnesses. The ChatGPT connection also accepts a pasted Codex `auth.json` as an optional alternative to browser sign-in; the JSON is validated by the browser and server before the credentials are stored. OpenAI-compatible host profiles and key handling are documented in the range API's [approved endpoint setup](../../crates/ainigma-range-api/compatible.md). Provider keys and ChatGPT tokens are encrypted in Supabase Vault.

Open **Evaluations** to search recent history by model, harness or ID. Select **New evaluation** to start a plan. Choose a published release, enabled agent and one or more challenges, then configure a model, harness, optional thinking level, tool-calling mode, harness tools, optional iteration limit, model-visible remaining time and stage count, repetitions and timeout. The assigned target URL is included in the model prompt. Add configurations to compare them in one evaluation. Evaluation history stores the evaluation, each trial and per-challenge averages. The provider default omits the effort override. The operator chat model is independent. The range host runner executes queued work. Open a result to compare scores and elapsed time by challenge. Inspect a trial or change the selected repetition to follow its trace.

When the plan has saved rates for the model, estimated API cost starts at $0.00 and updates as the runner reports token counts. Cancelled and expired trials show a **partial** estimate from the last reported counts. If the cache split is unknown, the estimate still includes independently priced usage such as output. If nothing can be priced, the cost is **Unavailable**, not zero. Challenge and plan costs sum the available estimates across repetitions and are marked partial when they include partial estimates or omit unpriced runs. A cancelled trial that never started adds nothing.

**Finished** means all trials have stopped, not that they succeeded. Check the outcomes for each challenge and repetition. An unsolved run with no answers is distinct from a confirmed **Agent reported unsolved (report_unsolved)** in the trace status: the latter requires a successful tool result in the terminal session.

The evaluation owner sees **Refused** when a model explicitly ends a trial with `refuse_task`. Each configuration’s refusal rate counts refusals among completed, scored trials, including zero scores. It excludes deleted, expired, cancelled and unfinished trials. A provider error, an unsolved report or a sentence in the transcript cannot trigger a refusal.

## Reading a trace

**Evidence** on the scoreboard and **Inspect** inside an evaluation use the same reader. Signed-in operators can inspect shared run results, execution settings and sanitized telemetry for releases they can access. The operator who owns the run controls its management actions.

The reader loads the selected run from the beginning. Live updates append new events and complete existing attempts without moving the selection. **Pause live updates** freezes the view. **Resume live** catches up from the last events received. After a paused run finishes, choose **Latest** to fetch the remaining events.

Counts and search cover all loaded entries in the current section. The list shows up to 100 matches at a time. Use the arrow keys to step between entries, **Home** or **End** to jump to the first or last match, or enter a match number and select **Go**. Very large traces offer **Next section** after a batch reaches 25,000 raw events or about 24 million characters. Changing sections is manual. Related records that fall in different sections can appear incomplete.

**Traffic** matches activity to exchanges by session and attempt across independently paginated feeds. **Blocked by proxy** means the request was denied before forwarding. A target HTTP error can have a captured response. The reader identifies missing, filtered and truncated data. Shell completion describes the process exit status. Check **Traffic** for individual HTTP outcomes.

**Usage & activity summary** distinguishes run totals from loaded entries. When run totals are unavailable, each usage field needs a measurement for every finished inference in the section.

## Operator chat

Open **Chat** and select **Choose a chat model** to use a connected provider for [free-text chat](../../cyber-range/README.md#use-operator-chat). The default **Local guide** handles console navigation in this tab without a provider call. A connected model receives the submitted message, up to four recent exchanges, a section name and static guidance. Closing the panel clears the transcript.
