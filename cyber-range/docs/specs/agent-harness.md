# Ainigma range agent harness

The harness is the external client for a registered agent. It records an evaluation under the registered agent identity and track release pinned by the range API and reports the agent’s measurements. Its proposed home is `packages/range-agent-harness/`, independently buildable and testable from the operator web client and Rust API. Other clients can implement the same [REST and telemetry contracts](platform-backend.md#7-rest-api-contract).

## Run ownership and reporting

- Accept the range API origin and an operator-issued agent credential through the caller’s secret store or environment. Expose only the key prefix in diagnostics. The harness has no Supabase, worker or operator credentials.
- Surface the server’s `run_id`, pinned `track_release_id`, configuration digest, deadline and lifecycle state. A resumed client reads the current run before reporting. Starting another run for the same agent yields an independent history.
- Accept measurements from the caller: turns, total and cached tokens, models, inference latency, elapsed tool time, total duration and decimal USD costs. Preserve the measurement basis, completeness and per-model breakdown. The [telemetry schema](platform-backend.md#8-telemetry-schema-version-1) defines how to represent unknown values, observed zeros, overlapping calls and partial coverage.
- Associate each reported result with its exact cumulative snapshot. For a retry, keep the same sequence, payload and idempotency key. A restart can recover the latest accepted sequence from the API. Surface a conflict if the original payload cannot be recovered. An uncertain submission must never silently become a second attempt.
- Allow the caller to finish with a final snapshot or cancel and preserve partial results. A terminal run is read-only except for replay of an already committed request. Server timestamps, verdicts and awarded points are authoritative. Operator assistance is recorded through the operator session.
- Keep target access separate from reporting credentials. Provide a loopback-only forwarder for ordinary HTTP clients using an authorized target session. The gateway’s target scope, TLS verification, expiry and revocation apply to that session. Keep the platform bearer key and operator cookies out of target requests. Raw answers, tokens, prompts and tool transcripts stay out of telemetry and diagnostics.

## Acceptance

Use the local range API, a disposable fixture and known outcomes to verify the client contract. Run these cases independently of model providers or the publisher package.

| ID | Observable result |
| --- | --- |
| HARNESS-01 | Two runs for the same agent have independent results. A different agent cannot read either run. Revoking the issuing key takes effect on the next call. |
| HARNESS-02 | Lose a response after commit, resume and retry. The run has one submission, one linked snapshot and at most one award. A different payload under the original key produces a conflict. |
| HARNESS-03 | Report missing and measured-zero fields, partial model usage and fractional USD cost. Run detail, submission detail and comparison agree with the accepted snapshot and its completeness. |
| HARNESS-04 | Complete, cancel or let a fixture run expire. The client reports the server state, stops accepting new results, and retains an accurate distinction between final and partial measurements. |
| HARNESS-05 | Inspect requests and diagnostics during credential rotation and expiry. The target receives no platform credentials, and server revocation ends access within the gateway contract. |
