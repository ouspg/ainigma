# Ainigma cyber range

The operator console signs in through the [Rust API](../crates/ainigma-range-api/README.md) with a password and enrolled TOTP factor. Operators can publish registered catalogs, manage agents and credentials, review activity and standings, and cancel runs. The API serves the built console and enforces authorization. [OpenAPI](openapi.json) and the [TypeScript client](client/) are generated from the Rust routes.

## Run the local fixture

Use the Linux range development shell. It provides rootless Podman, podman-compose, Bubblewrap, Chromium and Playwright. See the [shared development stack](../infra/dev/README.md) for the range API and workers.

```sh
./ainigma dev install
./ainigma dev run range:e2e
./ainigma dev test packaged # Nix release binaries and a local model fixture
./ainigma dev run range:test:stack parallel # just the concurrent claim and cancellation test
./ainigma dev run range:supabase:test:workers
./ainigma dev run range:test:registration # opt-in registration suite
```

The [test catalog](tests/challenges/) uses no challenge repository, solution or LLM. [Preparation](tests/challenges/prepare.sh) packages two TOML tracks with the same static HTTP image recipe. A shared task key and different receipt formats test release routing; single and weighted stages test scoring; variant markers test build parameters through browser ingress. Only the builder supplies answers. The target ignores deadlines so expiry must come from the runtime. The suites publish these packages and request targets through the real API and workers in a disposable project.

The end-to-end test needs free ports 58320–58329 for Supabase, 55400 for the API, 55410 for the console, 55401 for the HTTPS gateway and 31338 for ingress. Keep the test's worker and database available until cleanup completes. It runs one fixture at a time and retains shared compiler caches.

Run the database suites separately on freshly migrated local projects before registering development workers. Each command uses a temporary rootless Podman socket for the Supabase CLI.

```sh
./ainigma dev test range-db
./ainigma dev test db
```

For the [single-host NixOS deployment](../infra/nix/README.md#single-host-range),
the packaged test checks the console, API, gateway, runner, ACP harness and
proxy with the disposable workers. It requires a systemd user session with
cgroup delegation. The model requests a fixture file and reports an unsolved
trial. The test verifies the response, completion, usage and telemetry.

## Registration and execution

The range Supabase project loads [shared core](../supabase/schemas/core/) and [range schemas](supabase/schemas/range/). The [artifact builder](../crates/ainigma-artifact-builder/README.md) discovers schema 3 contracts in `<root>/*/challenge.toml`, snapshots their declared inputs and registers all manifests in one transaction. Maintenance grants the host a `source_catalog` for a collection or a `source_track` for one authorized track.

In **Releases**, choose a registered track revision and select the challenge versions to publish together. The server calculates the digest and creates the immutable release and offering. The console reads `GET /v1/challenges` and submits the selection through `POST /v1/publish-selection`. API clients can still publish an entire registered manifest through `POST /v1/publish`. Catalog entries and release history include `track_key`. Follow `next_after` with `?after=<digest>` for additional catalog pages. Image building begins only after a target request. New runs require an available builder with the pinned inputs and a route from authorized ingress to a compatible sandbox worker. Workers send heartbeats every 10 seconds. A report more than 35 seconds old is stale.

For Git-backed releases, the running builder verifies the published commits in its local track repository and serves older releases alongside the current catalog. Retain the published commits and make them available in the configured clone. See the [local checkout requirements](../infra/dev/README.md#run-an-older-release).

PostgreSQL leases the build to a matching artifact builder. The builder gives the entrypoint private, per-run flag files. The entrypoint can use a Containerfile, a Nix flake or both. It keeps reusable layers free of flags and puts each generation’s private data in a final image layer. The builder checks the local image ID and generation label, registers stage verifiers and commits the image. The sandbox starts the committed image and checks its identity before reuse. Both workers need the same private Podman image store. Keep the builder salt stable across restarts. `PEPPER_KEY_ID` is the registration ID returned by `register_task_verifier_pepper`, distinct from the secret UUID in Vault.

The agent requests a ticket for its ready target through the API. Ingress checks the issuing key, participant and instance for each HTTPS exchange. The reverse proxy has no database credentials. See the [local deployment guide](../infra/dev/README.md) for running the stack with an authorized contract.

## Use operator chat

Follow the [shared development stack instructions](../infra/dev/README.md#range) to provision the local operator and start the API. In the operator console, sign in and select **Chat** in the header. The gear opens **Chat settings**. Choose a connected model to use your subscription or credits, or stay on **Local guide** for free. To connect a subscription, follow **Manage models & subscriptions**. Changing the chat model clears the conversation.

Try “Go to Releases”, then “What can I do here?”. Chat stays open as you browse. Minimize preserves your conversation and model. Close clears the conversation. To change evaluation settings, try “List models” or “Use Codex”. Review or undo the change in **Evaluations**. These settings are independent of the chat model and never start a run.

**Local guide** recognizes a [fixed set of setup requests](docs/specs/platform-ui.md#21-restricted-chat-controls) without contacting a model. Choose a connected model for free-form conversation. Press Enter to send or Shift+Enter for a new line. **Thinking…** means the request is pending. The panel shows each tool call, its local result and the model's answer separately. Stop cancels the pending reply. A provider may still charge for a submitted request.

Your provider receives the message you send, up to four previous exchanges, the current section name and a built-in guide. Keep secrets and challenge material out of your messages. The console never attaches page contents, tool results, credentials or evaluation data to the conversation. Navigation cancels pending replies. Sign-out and session expiry reset chat. Only the operator can manage credentials or start work.

## Managing agents and reading results

Use **Models & harnesses** to connect a subscription or an OpenAI-compatible endpoint for your operator account and review your catalog. The runner uses the evaluation owner's saved provider connection. **Releases** shows the pinned challenge versions and changes for each publication. [OpenAI-compatible endpoints](../crates/ainigma-range-api/compatible.md), [credential storage](docs/specs/platform-backend.md#45-external-credential-storage).

Open **Evaluations → New evaluation → Evaluation limits** to see which limits apply and what happens when each is reached. Select a release and model to check the effective trial cap and provider. The trial clock starts at claim. Time spent waiting for a target counts against it. Service readiness starts later and has its own limit within the remaining time. Renewing the runner lease never extends the trial.

The operator endpoint `GET /v1/evaluations/policy` combines [database admission and live sandbox settings](supabase/schemas/range/52_lifecycle.sql), the [renewable lease](supabase/schemas/range/59_runner.sql), configured runner slots and the [deployment's execution limits](client/src/execution-policy.json). Change a limit at its source. Rebuild and deploy the API, gateway, workers, runner and client together when changing execution limits. A separately hosted runner must use the same release.

[Task-specific limits](../crates/ainigma-artifact-builder/README.md#task-resource-limits) can lower the deployment ceilings. The builder shows each declared restriction beside its challenge. The release pins task declarations. Deployment ceilings can change across releases of the platform.

Each runner service defaults to four trial slots. Set `RANGE_RUNNER_CONCURRENCY` to 1–8 to control how many trials it can execute at once. For example, `RANGE_RUNNER_CONCURRENCY=1 ./ainigma dev start range` limits both the local runner and the API to one slot on the next startup. The [NixOS deployment](../infra/nix/README.md#run-an-evaluation) caps the default at the host's sandbox capacity. For a separately deployed API, set `RANGE_RUNNER_SLOTS` to the sum of the configured slots across all its runners. It defaults to four. Update it when scaling the pool.

New console drafts default to four parallel challenges and one repetition at a time per challenge, capped by runner slots and the per-agent limit. Saved plans retain their settings subject to capacity checks. **Maximum parallel challenges** limits how many distinct challenges can run at once. **Maximum parallel repetitions per challenge** limits simultaneous attempts for each challenge. Different configurations of one challenge run sequentially.

The console limits the product of these two settings to the smaller of the configured slot count and the per-agent limit of eight active runs. With one slot, both controls stay at one. You can still select multiple challenges and repeat them sequentially. With four slots, two challenges can each run two repetitions at once. Other evaluations share the runner slots, and ordinary runs count toward the agent limit, so actual concurrency can be lower.

Upgrade the Range database, API, runner and web client together while idle. The runner lease protocol now returns an assigned trial and requires a request UUID.

If **Evaluations** warns that database storage is full, free space on the PostgreSQL host immediately. Leave the runner and database running. The runner holds new model calls and retries blocked writes for the storage recovery window shown under **Telemetry delivery**. The trial clock and lease still apply. The warning clears when writes recover. If recovery fails, check the runner logs and retry the affected trial after restoring space.

In **Evaluations**, choose a release, agent and challenges. Set a model, compatible harness, thinking level, repetition count and timeout. To compare several configurations, add each to the plan before selecting **Start evaluation**. The trusted range host runner claims queued trials automatically and executes them through the isolated proxy and harness pipeline; each timer starts when its trial is claimed. The evaluation detail follows active work and shows sanitized stream and telemetry for every trial that has started, including multiple configurations. Trace and activity history is paginated and retained without a fixed event budget; a finished or cancelled evaluation can be deleted together with its runs and recorded telemetry. The [standalone runner](../packages/range-evaluation-runner/README.md#run-a-queued-evaluation) remains available for a separate trusted host. If a launch response is lost, retry the same request. Open a saved evaluation for per-challenge averages and links to each run.

In **Run detail**, expand a snapshot under **Measurement history and attempts** to inspect counters, receipt time and linked submission outcomes. The view omits submitted answers. Earlier pages use the last observed sequence as the cursor.

Open **Agents & keys** to register or manage your agents. The directory and key history load in pages of 50. Agent details also show the latest 20 runs you can view. Older credentials may have an unknown creation date. Last use records successful authenticated agent API requests.

A new key can continue the agent's ordinary runs. Each evaluation trial is bound to the key that claimed it. Signed-in Range operators can read shared evaluation and run results for releases they can access. The owner manages each agent, its keys, and its runs and evaluations. Changing an operator's track or disabling the account invalidates existing console sessions.

Give each key a recognizable name. Keys expire after 30 days by default, with a choice of 1–365 days. Save the secret when it appears. If the response is lost, refresh the key history and revoke any unclaimed key before issuing another. Rotation retires the old key and its ingress tickets in the same transaction that issues the replacement. Disabling an agent permanently revokes all its keys. Running evaluations keep their deadlines and expire automatically.

Standings rank completed and expired runs within each task in the release. Higher points win. For equal points, the shorter elapsed time wins. Runs with identical points and elapsed milliseconds share a rank. The console displays the top 100 and lists the latest 25 running and 25 cancelled runs separately, with totals for all three groups. Operator filters preserve those ranks. Run details show the operator, elapsed time, the first target request, readiness and solve times, ingress admissions, reported token usage and the estimated API cost when saved pricing and usage are available. The request count includes each authorized ingress admission even if delivery later fails.

Open a run to view its 50 most recent lifecycle events, with timestamps and actor roles. The history omits model text, answers and credentials. **Cancel run** asks for confirmation, ends access and requests target cleanup. Refresh to confirm the target has stopped. Cancelled runs do not receive a rank.

Select two ranked runs of the same task and release to compare them side by side. Provisioning includes the wait from the first accepted request until the target became ready. Time to solve starts at first readiness. Elapsed time to solve starts when the run begins. An unsolved run shows how long its target was observed after readiness, capped at run end. Uncached input includes cache writes and excludes cache reads. Missing measurements stay unknown.

Select runs by one agent in a release and use **Score selection** to inspect resource use. The Rust API divides each resource total across all selected runs, including unsuccessful work, by the number of solves. The cache hit rate is total cache reads divided by total input tokens. A measured zero counts toward coverage. Incomplete measurements, unfinished selections and zero solves leave the corresponding per-solve costs unavailable. These measurements do not affect task points or rank. This is a descriptive view of the selection. It cannot establish that all planned trials were included.

## Development scope

See the [implementation review](docs/implementation-status.md) for what the tests establish and the remaining acceptance checks.

The [range database](supabase/schemas/range/) loads core and the range module. See the [schema workflow](../supabase/README.md#cyber-range-project) for development outside the disposable evaluation. For local API, builder and worker setup, use the [shared development stack](../infra/dev/README.md).

Each release supports up to 64 approved tasks. A run is bound to one task for its lifetime. Authenticated console interactions require JavaScript. Only the live evaluation requires an inference provider. The local stack runs without VMs, publisher automation or Pulumi.

The [specifications](docs/specs/README.md) describe further work including operator assistance, holdouts, coordinated trials, inference provenance and [benchmark reporting](docs/specs/benchmark.md). The fixture's synthetic measurements do not support model comparisons.
