# Local range API and HTTPS reverse proxy

One release can publish up to 64 tasks as one offering. A run selects exactly one task. Supabase Auth verifies operator identity. The Rust API enforces the control contract using its restricted database role. Ingress authorizes target connections. Neither the API nor the reverse proxy needs the container engine socket.

## Running locally

Build both binaries with `nix develop .#range -c cargo build --locked -p ainigma-range-api`. The Linux package is `nix build .#packages.x86_64-linux.range-api`. Start the binaries with separate environments. The [local registrar](../../infra/dev/README.md#range) stores service passwords in Supabase Vault and delivers only the required secret to each service at startup. Never put credentials in command arguments, browser storage or persistent environment files.

For a managed host, inject the restricted login from Vault as `RANGE_DATABASE_URL` in process memory. Assign a separate login to each catalog owner. Before provisioning [provider keys](compatible.md) or connecting [ChatGPT](../../packages/range-evaluation-runner/README.md#connect-the-subscription), apply the range migrations and [Vault permissions](../../supabase/README.md#vault-access). As administrator, set `log_parameter_max_length` and `log_parameter_max_length_on_error` to zero for the API login and reconnect. Credential reads and writes check these settings before using Vault. The API uses private database functions and needs no Vault grants.

| Control variable              | Value                                                                                                                                       |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `RANGE_DATABASE_URL`          | Restricted PostgreSQL login allowed to assume only `ainigma_range_api`                                                                      |
| `RANGE_PUBLISHABLE_KEY`       | Range Supabase publishable key or legacy anon key                                                                                           |
| `RANGE_SUPABASE_URL`          | Supabase origin, default `http://127.0.0.1:55321`. The process appends `/auth/v1`.                                                          |
| `RANGE_LISTEN`                | Loopback listener, default `127.0.0.1:55400`                                                                                                |
| `RANGE_ORIGIN`                | Exact operator origin, default `http://localhost:55400`                                                                                     |
| `RANGE_UI_DIR`                | Optional trusted static build such as `apps/range-web/dist`. The API reads `index.html` and approved `_astro` assets once at startup.       |
| `RANGE_CATALOG_FILE`          | Optional absolute path to the host's public JSON catalog snapshot under 128 KiB. Replace atomically.                                        |
| `RANGE_CATALOG_OWNER`         | Operator user UUID required to read a personal catalog. An unowned snapshot is visible to every authorized operator.                        |
| `RANGE_CHATGPT_CALLBACK_PORT` | Optional fixed loopback port for local browser sign-in. The API chooses a free port by default.                                             |
| `RANGE_CODEX_AVAILABLE`       | For a separate trusted runner, set to `1` if its host has the Codex executable or `0` otherwise. Defaults to checking the API process PATH. |
| `RANGE_COMPATIBLE_FILE`       | Optional private [OpenAI-compatible endpoint profiles](compatible.md) for the catalog owner.                                                |

Run `nix develop .#range -c cargo run --locked -p ainigma-range-api --bin ainigma-range-api`. Use the configured operator origin in the browser so the secure, host-only session cookie works on localhost. A non-loopback origin requires an HTTPS terminator in front of the loopback listener. The API accepts up to 16 KiB of JSON per request, 32 simultaneous requests and 64 open connections. It polls for expired runs every two seconds.

| Gateway variable     | Value                                           |
| -------------------- | ----------------------------------------------- |
| `RANGE_GATEWAY_CERT` | PEM certificate chain covering `*.targets.test` |
| `RANGE_GATEWAY_KEY`  | Protected PEM private key for that certificate  |

Run `nix develop .#range -c cargo run --locked -p ainigma-range-api --bin ainigma-range-gateway`. The reverse proxy listens on `127.0.0.1:55401`. It needs only the TLS certificate and private key. Give it no database URL, Auth credentials or agent key.

## Target access

1. Request the target with the agent key and poll the run until the API returns its ready URL. Resolve the hostname in `https://<instance-uuid>.targets.test:55401/` to loopback and trust the local CA. Keep certificate and hostname verification enabled.
2. Send `POST /v1/ingress-tickets` with the agent key and `{"run_id":"<uuid>"}`. Keep the returned `ticket` and `expires_at` in memory. Issuance replaces the same key's previous ticket for that instance. After a lost response, issue another ticket.
3. Attach `X-Ainigma-Ticket` only to requests to that exact origin. Never forward it across a redirect. The reverse proxy checks SNI and Host, sends the instance and ticket to [ingress](../ainigma-ingress-worker/README.md) at `127.0.0.1:31338` and waits for admission before sending HTTP. The application receives neither the ticket nor the agent key.

One TLS connection carries one HTTP/1.1 request. The proxy preserves application paths, queries, cookies, authorization and binary bodies. It rebuilds framing, strips hop-by-hop, routing and platform headers, rejects tunnels and protocol upgrades, and returns redirects to the client. The local limits are 1 MiB per complete forwarded request, 4 MiB per response body and 3.9 seconds per connection, subject to earlier ticket expiry. Keep the plaintext ingress listener private.

**Upgrade** — The range migration retires `/v1/target-credentials` and invalidates outstanding `rt_` tokens. Upgrade the client, API, ingress and reverse proxy together. Remove the old gateway database login from deployment secrets and request fresh ingress tickets for ready runs. Refresh the console session to obtain the current CSRF proof.

## Control contract

[OpenAPI 3.1](../../cyber-range/openapi.json) describes the versioned operations. Use [the TypeScript client](../../cyber-range/client/src/index.ts) with `createRangeClient(origin)`. The generated response validators run without dynamic code evaluation.

- Sign in with an administrator-provisioned password and a verified TOTP factor. The API selects the first verified TOTP factor. Send the exact Origin on login and on every operator mutation. Retain the returned CSRF proof in memory and send it as `X-CSRF-Token` with operator mutations. Revalidate the session via `GET /v1/session` after reload. Supplying the proof on subsequent reads also protects against a session switch in another tab.
- Supabase Auth owns operator sessions. Rust sets the native access and refresh tokens in two host-only HttpOnly cookies and renews them on demand. Accept both cookies on every response. Logout revokes the current Auth session. Configure the [range Auth settings](../../cyber-range/supabase/config.toml) with five-minute access tokens, rotation, a 30-minute inactivity limit and an eight-hour maximum. The database enforces those session limits on reads and writes between refreshes.
- Deploy the native-session migration, Auth settings and Rust API together. Existing operators must sign in again. Use a dedicated HTTPS hostname. Rust applies the security headers, including a fresh CSP nonce for each page. The development server obtains those headers from Rust with a credential-free `HEAD /` request.
- The Rust API manages a personal subscription when `RANGE_CATALOG_OWNER` is set, the operator origin is `http://localhost:55410` and no external `RANGE_CATALOG_FILE` is set. The callback and browser must share loopback. Browser authorization and manual submissions use the same owner-bound Vault registration. The runner requests inference over private pipes. Only the trusted Codex adapter needs a short-lived access token. Refresh tokens stay in the API and Vault.
- `GET /v1/catalog` returns the last observed harnesses, providers and models. An unconfigured catalog is empty. When `managed` is true the owner can post `connect`, `refresh`, `disconnect` or `import` (with the pasted `auth` JSON) as the `action` to `POST /v1/catalog/connection`. Treat the returned loopback continuation as single-use and private. Check `revocation_unconfirmed` after disconnect.
- `POST /v1/catalog/chat` requires a live catalog-owner session both before and after the provider request. Send `request_id`, `provider`, `model`, an optional section `view` and either a `message` with optional `history` or a legacy [console intent](src/chat.rs). A message can contain 4,096 characters. History contains at most four complete `{user, assistant}` exchanges, oldest first. Assistant text can contain 1,800 characters. The entire request must fit in 16 KiB. A plain answer has `tool: "reply"`. A model requesting a UI action returns one approved intent and its matching tool. Arguments, tool results and page data stay in the console.
- Match a chat error's `X-Request-ID` response header to the server-generated `operator_chat` turn ID in the API log. For provider failures, check the HTTP status, media type, error code, parameter, redacted detail and JSON parse position when available. Diagnostics exclude authorization headers, cookies, request bodies and model output. Incomplete or ambiguous replies cannot invoke a tool. Retrying is an explicit new request and can consume credits.
- Configure [OpenAI-compatible connections](compatible.md) with `RANGE_COMPATIBLE_FILE` and `RANGE_CATALOG_OWNER`. The owner manages approved profiles using `POST /v1/catalog/compatible`. Use the models and supported harnesses returned by the catalog.
- Queue a plan through `POST /v1/evaluations` with a stable request UUID, release, agent, tasks and up to eight configurations. An agent claims one trial with `POST /v1/evaluations/claim`. Keep the same request UUID on uncertain claims. Each claimed trial opens a fresh run and starts its own timeout. The assigned agent can request one compatible provider completion through `POST /v1/evaluations/inference`. An interrupted completion consumes that grant.
- List evaluation history with `GET /v1/evaluations`. Read individual trials and per-task, per-configuration means via `GET /v1/evaluations/{evaluation_id}`. Only completed and expired trials count toward means. The operator can stop outstanding work through `POST /v1/evaluations/cancel`.
- Agent requests to the API use `Authorization: Bearer <agent key>`. Keep the key separate from the ingress ticket. Issuance discloses each secret once.
- Operators can list agents with `GET /v1/agents` and inspect key metadata and up to 20 authorized recent runs with `GET /v1/agents/{agent_id}`. Each page holds up to 50 agents or keys. Pass the returned `next_after` UUID as `?after=<uuid>` until it is null.
- Issue a key with `POST /v1/keys` and an `agent_id`, or replace an active key with `POST /v1/keys/rotate` and its `key_id`. Both accept an optional trimmed name of 1–64 characters and `expires_in_days` from 1 to 365, defaulting to 30. After an uncertain response, inspect the agent's keys and revoke any unclaimed key before issuing another. Disabling an agent with `POST /v1/agents/disable` revokes all its keys.
- `POST /v1/publish` returns the ordered `tasks` list of task IDs and keys. The top-level `task_id` identifies the first task for compatibility. Pass `release_id`, `task_id` and a fresh `request_id` to `POST /v1/runs`. Only a single-task release allows omission of `task_id`. Reusing a request ID for a different task conflicts.
- `GET /v1/challenges` lists up to 64 live manifests from the operator's authorized tracks. Each includes its `track_key`. When `next_after` is present, pass that digest as `?after=<digest>` for the following page.
- `GET /v1/releases` lists ten authorized releases per page. Pass `next_after` as `after`. Each release includes its `track_key` and compares versions and removals against the previous publication on that same track. A missing predecessor means no comparison is available to this operator.
- Operators can send `agent_id`, `release_id`, `task_id` and a fresh `request_id` to `POST /v1/runs/assign`. Use Origin and the CSRF proof, retaining the same request on an uncertain retry. Only the assigned agent can use an agent key to continue the run. Selecting a prior release does not change any other run.
- `GET /v1/runs/{run_id}/evidence` lists up to 50 cumulative snapshots for staff with their linked attempts and no submitted answers. Pass `next_before` as `before` to inspect earlier observations.
- With an operator session and offering access, `GET /v1/runs/{run_id}/activity` returns the latest 50 lifecycle events, newest first. Each contains only `occurred_at`, `actor` and `action`. To cancel an active run send `POST /v1/runs/cancel` with `run_id`, Origin and the CSRF proof. A retry on a cancelled run returns the same status. Completed or expired runs return 409. Poll the run to confirm target cleanup.
- `POST /v1/submissions` accepts a `stage_key`. Omit it only for a single-stage task. Supabase core checks the answer, counts incorrect attempts and awards that stage once. The run response reports `points`, `max_points`, `incorrect_attempts` and ordered `stages`. Partial points can be fractional. Core stores exact rational awards. The JSON representation is for display.
- Release standings show up to 100 ranked runs and up to 25 each of provisional and cancelled runs, with totals for each group. Ranking and comparisons are scoped to one task within the release. Equal scores share a rank. Only a single live run with a ready target exposes its HTTPS URL.
- Preserve the original request UUID and body across uncertain starts, target requests, submissions and closures. Replays always require current access. Check `Retry-After` on 429 and 503. Treat changed-content conflicts as terminal for that request identity.
- Require a final snapshot when completing a run. A sequence and RFC 3339 capture time with no counters explicitly report unavailable measurements. A measured zero is preserved. Supply a counter only when it covers all attempts through that snapshot. Unavailable counters stay unknown even if an earlier snapshot reported a value.
- Operators can send a `run_ids` array to `POST /v1/benchmarks` with CSRF proof. Select 1–64 distinct runs for one agent in one release. Each run requires offering access. The response includes solve and stage counts, median time to solve, weighted cache hit percentage and per-resource coverage, subtotals and costs per solve. For example, 900 reads from 1,000 inputs and 100 reads from 200 inputs give 1,000 / 1,200 = 83.33%. The denominator for costs is the number of solved runs. Unsuccessful work counts toward cost.
- Server measurements include elapsed time, incorrect submissions and ingress admissions (`http_requests`). They exclude requests rejected before admission. Runner measurements include tokens, cache reads and writes, reasoning tokens and tool calls. Reported efficiency needs completed runs and full coverage. Expiry preserves the latest observations without certifying a final snapshot. Selections with running or cancelled runs have no comparable costs. This endpoint provides descriptive results for existing runs. It cannot verify experiment completeness or model identity.

## Regeneration and checks

Run the following from the repository root in the range shell. CI builds the same server with crane and verifies both generated outputs against the OpenAPI document.

```bash
nix develop .#range -c vp install
nix develop .#range -c cargo run --locked -p ainigma-range-api -- openapi \
  | vp fmt --stdin-filepath cyber-range/openapi.json > cyber-range/openapi.json
nix develop .#range -c vp run range:client
nix develop .#range -c vp run range:check-client
nix develop .#range -c vp check --deny-warnings cyber-range/client
nix develop .#range -c cargo test --locked -p ainigma-range-api
nix develop .#range -c cargo clippy --locked -p ainigma-range-api --all-targets -- -D warnings
```
