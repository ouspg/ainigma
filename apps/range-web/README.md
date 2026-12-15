# Range scoreboard preview

Sign in to the local development console and open **Scoreboard**. The **Sample data** label identifies fictional runs. Evidence links stay in the same sample snapshot. **Standings** continues to query the authenticated API for real results.

The standard build excludes the fixture. To build a separate preview from the repository root, use a fresh output directory.

```sh
preview_dir="$(mktemp -d)"
nix develop .#range -c vp run --filter @ainigma/range-operator build --mode demo --outDir "$preview_dir"
```

## Local catalog and API

Follow the [range setup](../../infra/dev/README.md#range). With the range database and operator ready, run `vp run range:start` in the range shell and open [the console](http://localhost:55410). Astro forwards `/v1/` to the same Rust API on port 55400 that serves agents. This API manages subscriptions, model discovery and chat. The catalog belongs to the development operator by default. To use a different enabled operator or approved compatible endpoints, set `RANGE_CATALOG_OWNER` or `RANGE_COMPATIBLE_FILE` before launch.

## Models and evaluations

Use **Models & harnesses** to connect providers and review their available models, thinking levels and harnesses. The ChatGPT connection also accepts a pasted Codex `auth.json` as an optional alternative to browser sign-in; the JSON is validated in the browser and server before the credentials are stored. OpenAI-compatible host profiles and key handling are documented in the range API's [approved endpoint setup](../../crates/ainigma-range-api/compatible.md). The range project stores provider keys and [ChatGPT tokens](../../packages/range-evaluation-runner/README.md#connect-the-subscription) encrypted in Supabase Vault.

Create and start work from **Evaluations**. Choose a published release, enabled agent and one or more challenges, then configure a model, harness, optional thinking level, repetitions and timeout. Add multiple configurations to compare them in one evaluation. The page shows the planned trial count and stores the evaluation, per-trial results and per-challenge averages in recent evaluation history. The provider default omits the effort override. The operator chat model is independent.

## Operator chat

Open **Chat** and select **Choose a chat model** to use a connected provider for [free-text chat](../../cyber-range/README.md#use-operator-chat). The default **Local guide** handles console shortcuts in this tab without using credits. A connected model receives the submitted message, up to four recent exchanges, a section name and static guidance. Keep secrets out of the conversation. Closing the panel clears the transcript.

## Estimated token prices

The preview uses a single [generated rate card](src/lib/pricing/rate-card.json) for all sample runs. **Evidence** shows the exact calculation, tariff, source, retrieval date and revision. Totals use unrounded amounts. A subtotal identifies how many runs have prices. Missing usage and unsupported tariffs stay unpriced.

The [provider adapters](scripts/pricing-providers.ts) read [OpenAI's standard pricing table](https://developers.openai.com/api/docs/pricing.md) for ChatGPT API-equivalent estimates and the [OpenRouter models API](https://openrouter.ai/docs/guides/overview/models#pricing-object) for OpenRouter routes. The first card covers four OpenAI models at short-context rates with 30-minute cache writes and one OpenRouter model with no cache-write rate. OpenRouter pricing support does not add an inference connection. No pricing request includes a run, credential or usage report.

From the repository root in the range development shell, check the official sources with

```sh
vp run --filter @ainigma/range-operator pricing:refresh
```

Review the proposed rates in USD per million tokens. Run the printed approval command to update the card, then run `vp run --filter @ainigma/range-operator test` and commit the generated file with the change. The importer keeps the current card if a fetch fails or the sources change between review and approval. The test suite checks the card offline. Rebuilding the preview recalculates the fictional runs against the approved card.

## Connecting live results

[The scoreboard model](src/lib/scoreboard.ts) extends the generated `Standing` type with recorded evaluation settings and a price result. For live runs the server must supply the preserved estimate or reason for its absence, plus comparison groups with assignment, effective limits, brief access and assistance. The current standings endpoint does not supply all those fields.

The data handoff is in [console.ts](src/lib/console.ts). Once the authorized API supplies those groups, pass a validated snapshot to `scoreboard.replace` and call `scoreboard.open` for the current route. Preserve server ranks, ties and unknown measurements. Discard responses after session or route changes. Keep errors and empty results separate from [sample data](src/lib/scoreboard-samples.ts).

The [view](src/lib/scoreboard-view.ts) filters and presents the snapshot. Its evidence links resolve within that snapshot, so they cannot issue a live run lookup with a sample ID.
