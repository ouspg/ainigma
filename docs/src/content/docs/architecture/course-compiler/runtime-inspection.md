---
title: Runtime inspection
description: Read-only diagnostics for the active offering, archived snapshots, workers, and queues.
---

Runtime inspection is a planned capability of the `ainigma` developer/operator CLI. It connects
course requirements to deployment evidence so operators can see why a course is unavailable or
work is not progressing. It is not implemented yet, and it is not a prerequisite for offline
[course compilation](../course-compiler.md).

## Three distinct states

| State     | Authority                                                                  | What to compare                                            |
| --------- | -------------------------------------------------------------------------- | ---------------------------------------------------------- |
| Intended  | Checked local source or an immutable compiled artifact                     | Required capabilities, contracts, and pinned worker builds |
| Published | The current offering's assignment/runtime bindings or an archived snapshot | What the deployment is supposed to run or retain           |
| Observed  | Timestamped worker telemetry, leases, queue metrics, and recorded errors   | What has actually been reported                            |

Local-versus-published differences are pending changes, not necessarily deployment errors.
Published-versus-observed differences can indicate runtime drift. Never compare a changed local
checkout to live workers and report every difference as a broken deployment.

Observation is not a guarantee of future availability. Missing permission, missing telemetry,
unsupported API versions, timeouts, or stale heartbeats produce an explicit unknown/incomplete
result, not a healthy deployment. A heartbeat alone does not prove that a worker can complete a job.

## Command boundary

The proposed `ainigma inspect` command returns a bounded snapshot. Optional `--watch` repeats that
inspection with a bounded polling rate and backoff; `--json` emits a versioned machine-readable
report. No additional long-running monitoring service is required.

Select the deployment/profile explicitly and allow filtering by course offering, run, worker kind,
and time window. Preserve `--target <offering-key>` for course targeting; the deployment-selection
syntax remains part of the CLI configuration TODO. Enforce authorization and data limits on the
server as well as in CLI arguments.

Keep `course diff` for proposed release changes and `inspect` for deployment diagnosis. Neither
command repairs rows, retries jobs, changes bindings, or deploys workers. Any future repair command
needs a separate, explicit side-effect and authorization contract.

## Useful findings

- Published release or task/runtime binding differs from the selected artifact.
- No observed eligible worker matches the required capability, contract, and exact pinned build.
- Work for the current published offering is being handled by conflicting worker builds, or an
  archived offering is starting non-cleanup work. Use the
  [instance-wide version rule](../course-compiler.md#worker-capabilities-and-version-consistency).
- Eligible work is aging, leases repeatedly expire, recorded attempts fail, or cleanup remains
  unfinished. Distinguish delayed work, occupied capacity, and failed work rather than treating
  every non-empty queue as unhealthy.
- Recent, redacted operation errors help explain a specific affected run or course.

Workers must publish authenticated build identity, supported contracts, heartbeat/progress, and
operation outcomes. Supabase cannot infer these just from a polling connection. Correlate that
telemetry with authoritative run/lease state and approved deployment metadata. Queue read counts
alone are not an authoritative application retry count or proof of an error.

Each finding includes scope, expected value, observed value, observation time, severity, evidence,
and a suggested next check. Label inferred causes as hypotheses. Use a consistent database
snapshot where possible and report source timestamps when observations cannot be atomic.

Illustrative output, not a live deployment report:

```text
Course: software-hardware-security
  Pinned worker:          artifact-worker@2.1.0, build sha256:…
  Eligible workers seen:  0
  Other build seen:       artifact-worker@2.0.4
  Finding:               required worker build not observed
  Next check:            inspect the pinned worker deployment and its telemetry
```

## Read-only access and queue safety

Use an authenticated, restricted diagnostic API over approved read-only data, or a separately
authorized read-only database connection for operator tooling. Avoid exposing private tables or
accepting arbitrary SQL merely to support inspection. Diagnostic permissions must not grant queue
consumption, publication, or repair authority. Supabase roles support separate object permissions;
`service_role` is elevated access, not a read-only diagnostic credential.
See [Supabase roles](https://supabase.com/docs/guides/database/postgres/roles).

PGMQ's `read` changes message visibility and `pop` removes messages. Do not use message-consumption
functions for inspection. Use metrics such as queue length and oldest-message age, and approved
read-only projections for course/run-specific details. A shared queue's aggregate metrics must not
be presented as one course's backlog. See [PGMQ functions](https://pgmq.github.io/pgmq/api/sql/functions/).

The documented `pgmq_public` API exposes message-processing helpers, not the complete diagnostic
interface required here. Do not assume worker state or `pgmq.metrics` is already exposed through
Supabase HTTP APIs. Verify supported functions against the deployed extension/API versions and
keep hosted-only observability features optional for local and self-hosted deployments.
See [Supabase Queues API](https://supabase.com/docs/guides/queues/api).

Default reports contain identifiers, aggregates, and redacted error codes. Do not expose expected
answers, secrets, credentials, unrestricted queue payloads, or learner data. Bound query cost,
result count, time range, and polling frequency. Never bundle operator credentials or diagnostic
access into learner artifacts. Reuse existing logs/metrics systems for historical charts and
alerting instead of building another observability platform into the compiler.

## Current TODO

- [ ] Specify deployment/profile selection and course/run filters.
- [ ] Define versioned, runtime-validated snapshot and finding formats, including unknown states.
- [ ] Define the required worker telemetry and approved diagnostic data sources.
- [ ] Implement scoped read-only access with permission, redaction, and query-budget tests.
- [ ] Compare intended/published/observed state without misclassifying unpublished changes.
- [ ] Add fixtures for missing workers, mixed builds, stale reports, queue delays, lease expiry,
      retries, cleanup failures, and insufficient permissions.
- [ ] Verify inspection never changes queue visibility, read counts, leases, or application rows.
- [ ] Add bounded watch mode and JSON output after snapshot inspection works.
