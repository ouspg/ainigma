The database and web UI now use one assignment-workspace lifecycle for generated files and optional remote instances. The learner explicitly starts generation; the UI no longer assumes that an instance already exists.

One consequential detail: adding prose and adding runnable assignments currently follow different deployment paths. The “latest web content” offering can pick up new week pages, but the database intentionally refuses assignment publication until that offering is tied to a course release.

The web app now provides an explicit **Start lab** or **Prepare files** step and initiates assignment generation only after that learner action.

### Adding weeks and assignments

With the current “latest web content” offering:

- New week pages become available when the web app is rebuilt and deployed.
- Runnable assignments are different: they require database publication and immutable assignment versions.
- The database currently rejects assignment publication for an offering without a release: `course_offering_release_required_for_assignments` in [12_assignments.sql](/Users/nicce/teaching/ainigma/supabase/schemas/12_assignments.sql:142).
- The necessary atomic database function already exists in [42_assignment_publication.sql](/Users/nicce/teaching/ainigma/supabase/schemas/42_assignment_publication.sql:4), but `ainigma course publish` remains a stub in [program.ts](/Users/nicce/teaching/ainigma/packages/publisher/src/program.ts:12).

Therefore the next publishing milestone should be:

1. Build an immutable course release containing assignment definitions and versions.
2. Call `private.publish_assignment_release`.
3. Advance the offering to that release.
4. Continue serving prose/pages from the latest deployed web content if that remains the desired presentation model.

Each assignment update should produce a new version and content digest. Existing learner generations remain pinned to the version from which they were created. Removing an assignment from a later release should also explicitly disable it; omission alone does not remove the existing offering assignment.

### Assignment generation path

The implemented flow is:

```text
Prepare files / Start lab
  → request_assignment_generation
  → build assignment artifact
  → expose 1..16 downloads for an artifact-only assignment, or
  → optionally provision an instance
  → expose instance downloads, ticket and connection commands when the instance is ready
```

`public.request_assignment_generation` already performs learner authorization, deadline checks, idempotency, version checks and queueing in [29_assignment_participant_api.sql](/Users/nicce/teaching/ainigma/supabase/schemas/29_assignment_participant_api.sql:6).

For challenges with instances, the remaining runtime requirements are:

- A release-published remote-instance assignment with capabilities, labels, subparts, verifier metadata and ingress policy. The shellcoding sample publishes one assignment per target (`shellcoding-lab3-task-1`, `-task-2`, `-task-3a`, `-task-3b`), each with one generated `answer` subpart.
- An artifact-builder worker. The temporary shellcoding executable now lives in [`crates/ainigma-artifact-builder`](/Users/nicce/teaching/ainigma/crates/ainigma-artifact-builder/README.md) and is deliberately limited to those four variants; the database leasing/completion API remains in [35_assignment_artifact_builder.sql](/Users/nicce/teaching/ainigma/supabase/schemas/35_assignment_artifact_builder.sql:6).
- The existing sandbox worker, registered with compatible assignment capabilities and adequate capacity.
- The ingress worker and front-end proxy.
- Worker logins, registrations and encrypted credentials.
- Enabling staging admission and ingress. They are currently deliberately disabled in [ainigma-worker.nix](/Users/nicce/teaching/ainigma/infra/nix/hosts/ainigma-worker.nix:11) and [ainigma-front.nix](/Users/nicce/teaching/ainigma/infra/nix/hosts/ainigma-front.nix:32).
- An artifact-builder login in the staging worker configuration; currently only publisher, external-access, instance and ingress logins are configured in [Pulumi.staging.yaml](/Users/nicce/teaching/ainigma/infra/pulumi/worker-logins/Pulumi.staging.yaml:1).

The remaining runtime gap is deploying and credentialing the artifact-builder process. Its worker engine and output contract are reusable; the current shellcoding build strategy intentionally remains specific to the four lab assignments.

### Supported output shapes

- `artifact`: one or more downloadable files and no remote instance.
- `instance` with no downloads: a remote instance only.
- `instance` with downloads: one remote instance plus one or more downloadable files.

Each file has a validated filename, media type, SHA-256 digest and size. The
limits are 16 files, 50 MiB per file and 200 MiB in total. Files are visible
only for the learner's current ready generation and are delivered through a
short-lived, assignment-bound signed URL. The same output manifest can later
feed a “Mark ready for review” action without coupling review state to artifact
generation.

### Current web behaviour

The learner flow now follows the lifecycle below. A dedicated learner-safe RPC combines generation
and instance orchestration state, while the existing ingress RPC remains responsible for ready connection
details. Ticket and command controls are shown only when both report readiness. Transitional states
poll with bounded backoff, and terminal failures expose a stable category and generation correlation
reference rather than raw worker errors.

### Recommended UI contract

Use **Start lab** for assignments with a remote instance and **Prepare files**
for artifact-only assignments. “Create instance” is never learner-facing;
instance creation is an infrastructure detail owned by the workers.

| State                | UI                                                                           |
| -------------------- | ---------------------------------------------------------------------------- |
| Not started          | Start lab / Prepare files                                                    |
| Building             | Preparing lab files… / Preparing files…                                      |
| Waiting for capacity | Waiting for lab capacity…                                                    |
| Provisioning         | Starting lab environment…                                                    |
| Ready                | Show downloads; for instance work also reveal ticket and connection commands |
| Stopped/expired      | Start new lab / Prepare new files                                            |
| Failed               | Retry, plus a support reference                                              |

The Start action calls the existing generation RPC with an idempotency key. The
UI then polls the combined learner-safe generation/runtime status with bounded
backoff. Raw worker errors remain private; failures expose stable categories
and a correlation reference.

The frontend Start/status flow is now implemented. Publication and artifact-builder deployment remain
the blockers before challenges with instances can run end to end outside local development.
