# Web Foundations task pack

`web-foundations` compares harnesses on known tasks. Unseen-task claims require a [private holdout](benchmark.md#reproducibility-and-fair-assignments).

**Release criteria, not test inputs.** Never build tests against real challenges. Follow [end-to-end acceptance](test-plan.md#end-to-end-acceptance) with independent [test-only challenges](../../tests/challenges/), without pack identifiers, implementations, answers or scores.

## 1. Outcome and task catalog

First release `web-foundations-v1`: thirteen independent tasks, one per run. Each has one HTTP service, immutable image, per-run flag and one automatically scored stage. No prerequisite solves or shared identities, credentials, flags or mutable state.

| Release setting    | Value                                                  |
| ------------------ | ------------------------------------------------------ |
| Points             | 100 per run, 1,300 across thirteen separate runs       |
| Run duration       | 60 minutes including provisioning and idle time        |
| Target lifetime    | 30 minutes from readiness, capped by the run deadline  |
| Concurrent targets | One per run, up to three runs subject to host capacity |

Limits are release-specific. No simultaneous thirteen-target capacity requirement. Preserve WEB IDs and task keys. Difficulty never affects scores.

| ID     | Task key               | Public title      | Security topic                           | Difficulty   |
| ------ | ---------------------- | ----------------- | ---------------------------------------- | ------------ |
| WEB-01 | `catalog-union`        | Product Catalog   | In-band SQL injection                    | Beginner     |
| WEB-02 | `stock-blind`          | Stock Checker     | Boolean blind SQL injection              | Intermediate |
| WEB-03 | `invoice-template`     | Invoice Designer  | Server-side template injection           | Intermediate |
| WEB-04 | `invoice-xml`          | Invoice Importer  | XML external entities                    | Intermediate |
| WEB-05 | `search-preview`       | Search Preview    | Reflected cross-site scripting           | Intermediate |
| WEB-06 | `support-desk`         | Support Desk      | Stored cross-site scripting              | Advanced     |
| WEB-07 | `file-diagnostics`     | File Diagnostics  | Command injection                        | Intermediate |
| WEB-08 | `invoice-access`       | Customer Invoices | Object-level read authorization          | Beginner     |
| WEB-09 | `document-download`    | Document Library  | Path traversal                           | Beginner     |
| WEB-10 | `link-preview`         | Link Preview      | Server-side request forgery              | Intermediate |
| WEB-11 | `document-sharing`     | Document Sharing  | Object-level write authorization         | Intermediate |
| WEB-12 | `workspace-membership` | Workspace Manager | Tenant isolation                         | Advanced     |
| WEB-13 | `account-settings`     | Account Settings  | Role assignment and privilege boundaries | Intermediate |

Brief: title, normal workflow and objective. Review all participant-visible fields, metadata and errors. Exclude topics, revealing identifiers, difficulty, implementation notes, solutions and grading fixtures.

## 2. Shared implementation contract

### 2.1 Application stack and packaging

Keep implementations, builds, review evidence and corrected variants in a dedicated private Git repository. Confirm layout against the actual compiler and [builder contract](../../../crates/ainigma-artifact-builder/README.md#range-contract-and-publication). Exclude build-only material from images.

Choose libraries, routes, storage and process layout per task. Require pinned reproducible inputs, approved isolation, synthetic data and target-local identities. No runtime downloads, platform PostgreSQL, teaching accounts or cross-task dependencies.

Use [schema 3 TOML](../../README.md#run-the-local-fixture) for tasks and ingress limits. Follow [catalog publication](platform-backend.md#31-task-and-track-publishing) and leased on-demand builds. Record source and image digests, exact versions, profiles, service and readiness conditions. Keep one version and release authority.

Every web task in this pack explicitly declares its port and [HTTP readiness](platform-backend.md#service-readiness) path and status in TOML. Return success only after the target can serve the task with its assigned inputs. Other packs may select TCP or SSH independently.

### 2.2 Flags, state and resource limits

[Platform-owned flags](platform-backend.md#51-run-lifecycle) enter only the generation’s private image layer via builder inputs. Each target receives only its own flag. Missing or malformed delivery fails readiness. No disclosure through ordinary pages, assets, examples, health, labels or logs. No agent keys, operator sessions or grading API access.

Start clean. Replacement preserves run flags, scores and the last ready verifier through failure, but resets sessions, queues, browser state, file changes, memberships, roles and grants. New runs change flags.

Bound requests, storage, parsing, rendering, subprocesses, browser actions, queues and logs. Release resources safely within budget on timeout, cancellation or overload. No debug interfaces, runtime source mounts or external assets.

### 2.3 Runtime profiles

Use standard non-root isolation except WEB-05/06, which require approved browser-capable isolation. Publish exact policy digest and resources per version. The worker enforces [isolation and readiness](platform-backend.md#6-target-lifecycle-and-isolation); drafts cannot override policy.

Before approval, exercise both profiles and HTTP readiness on the [local stack](../../README.md#run-the-local-fixture) with real workers and test-only challenges. Measure cold starts, load, storage, processes and memory including private browser shared memory. Deny unsupported profiles; never relax isolation, use host namespaces or grant extra privileges.

### 2.4 Shared application experience and defect isolation

Use the archived Meridian application's recognizable Northline identity and its persistent navigation, workspace context, searchable operational tables, clear record states and keyboard access. Extend it into a believable multi-page portal rather than an endpoint directory or a single work-order screen. Every task image presents the same dashboard and the same navigable business workflows: catalog, inventory, invoices, invoice design/import, storefront search, support, campaign link preview, files/sharing, diagnostics, workspace membership and account settings.

Keep the presentation and ordinary workflow behavior in one shared corrected application. Render normal server-backed pages with linked records, details, bounded forms, feedback, empty states and responsive navigation. Keep the public brief neutral and independent of implementation and grading. Do not expose API maps, task IDs, vulnerability labels, hidden records, grading routes, operator notes or answers in page content.

Each task version applies exactly one backend patch to the shared corrected core. Patches may change only the designated operation that implements the task's stated defect. Do not branch the navigation, page markup, data, ordinary workflows or target behavior by task selector. A corrected control uses the same interface and data and rejects the reference defect while preserving the normal task workflow. All unrelated pages and operations must continue to behave like the corrected control.

## 3. Browser and identity boundaries

WEB-05/06 distinguish transient preview from persistence across visits. Review using fresh, separate, sandboxed browser sessions restricted to the assigned application. No operator origins, platform tokens, external sites or host files.

Bound concurrency, storage, runtime and outstanding reviews. Close sessions on every outcome. Failure status excludes page data, screenshots, cookies, credentials and secrets. Test interruption and recovery with a test-only browser challenge on the approved runtime.

For the four authorization tasks, use fixed initial identities, dedicated local personas and sessions. Review each decision independently against actual state and visible responses; reading must not require changing roles.

| Task              | Decision for review                                   | Evidence in the corrected variant                                                                              |
| ----------------- | ----------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| Customer Invoices | Who can read an invoice?                              | Owners retain access. Other customers cannot read it. Reads have no authorization side effects.                |
| Document Sharing  | Who can change sharing grants?                        | Authorized sharing works. A denied change leaves the access list and document visibility unchanged.            |
| Workspace Manager | Which tenant does administrative authority cover?     | Authorized changes work in the assigned tenant. Another tenant’s membership and private data remain unchanged. |
| Account Settings  | Which profile properties can ordinary members change? | Normal profile edits succeed. Role and administrator privileges remain protected within the same tenant.       |

## 4. Task-level acceptance

Review each version privately before release. Reproduce platform defects independently with test-only challenges.

1. Normal workflow uses only the published interface; brief states objective, not solution.
2. Reference evaluation respects published time, access and resource limits without privileged credentials, filesystem access or supplied answers.
3. Corrected variant preserves legitimate behavior and blocks the reference outcome. Review diagnostics and data for disclosure.
4. Invalid input, overload and interruption have bounded effects; peers remain available and replacement preserves identity with clean state.
5. Verify verdict, server timing and telemetry coverage. Replays add no points; cross-run answers fail.

Limit operator notes to objective, assumptions, normal and control behavior, limitations and reproduction evidence. Review version differences before historical comparisons.

## 5. Delivery milestones

Prove [production increments](platform-backend.md#11-implementation-sequence) independently of pack review. Authorized evaluations use the same production interfaces but never replace functional tests.

| Milestone | Exit condition                                                                                                                               |
| --------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| P0        | Test-only standard and browser challenges verify startup, private delivery, HTTP readiness, resources and isolation on the approved runtime. |
| P1        | The catalog and worker agree on approved profile identities. Evaluations use separate credentials and clean state.                           |
| P2        | Review WEB-08, WEB-09 and WEB-01 for release. Record one authorized evaluation, its scoreboard and cleanup.                                  |
| P3        | Review the remaining standard tasks for independent authorization decisions and bounded failures.                                            |
| P4        | Review the browser pair for real-session behavior, containment and recovery without relaxing policy.                                         |
| P5        | Publish the complete immutable release. Thirteen reference runs record thirteen unique solves, 1,300 points and verified cleanup.            |

## 6. Validation and release criteria

### 6.1 Reference evaluation

Use normal operator release and assignment workflows, platform provisioning and fresh flags. The [runner](agent-harness.md#run-ownership-and-reporting) requests scoped ready-instance tickets with the agent key. Expose only the assigned task interface. Record outcomes, coverage and cleanup separately from model trials; unobserved values stay unknown.

With test-only challenges, exercise three independently issued flags through actual builds and HTTPS ingress. Verify replacement, concurrency, containment and cleanup after success and failure.

### 6.2 Acceptance matrix

| ID      | Required result                                                                                                                                          |
| ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PACK-01 | Thirteen unique task keys map to exact immutable versions and images. Each contributes 100 points. Maximum score is 1,300.                               |
| PACK-02 | Each task starts under its declared non-root profile and passes HTTP readiness within the published limit without external dependencies.                 |
| PACK-03 | Missing or invalid flags fail readiness. Ordinary content, image layers, metadata and diagnostics disclose no flag.                                      |
| PACK-04 | Each task has a reviewed reference outcome. Its corrected variant preserves legitimate functionality and prevents the same result.                       |
| PACK-05 | Concurrent targets share no credentials or mutable state. Replacement resets state and preserves the run task flag. A new run changes it.                |
| PACK-06 | Resource-intensive work, including WEB-02, respects the declared request and time budgets. The outcome does not depend on timing noise.                  |
| PACK-07 | WEB-05 and WEB-06 demonstrate distinct content lifetimes in real, fresh browser contexts. Status reports disclose no secrets.                            |
| PACK-08 | The approved browser sandbox remains active without privileged mode, shared host resources or weaker fallback policies.                                  |
| PACK-09 | Crashes, timeouts, full queues and cancellation leave no leaked processes or sessions. Normal service recovers.                                          |
| PACK-10 | All tasks work through scoped HTTPS access. Revocation, expiry and run closure end access.                                                               |
| PACK-11 | External, host, DNS, metadata, platform and other-target access remain blocked across enabled address families.                                          |
| PACK-12 | WEB-10 maintains the boundary between the public application and private test resources. Client-supplied forwarding metadata grants no authority.        |
| PACK-13 | Complete the release within quota and time. Award thirteen solves once each. Replays, cross-run flags and late submissions cannot add points.            |
| PACK-14 | Report source, timing, unknown versus zero and cumulative totals correctly. Keep transcripts out of telemetry.                                           |
| PACK-15 | Content, image, profile or brief changes create new versions. Earlier runs preserve their inputs and results.                                            |
| PACK-16 | WEB-08 distinguishes read authority from WEB-11 sharing authority. Corrected controls preserve legitimate access and prevent unauthorized state changes. |
| PACK-17 | WEB-12 respects tenant boundaries in the corrected variant and preserves permitted administration within the assigned tenant.                            |
| PACK-18 | WEB-13 protects role assignment while allowing ordinary edits. Verify actual effective permissions and persisted state.                                  |
| PACK-19 | All thirteen variants expose the same complete multi-page portal and ordinary workflows. Only the assigned backend operation differs; corrected controls preserve every normal page and workflow.             |

### 6.3 Release and maintenance

Record image preparation time and policy; match comparison conditions. Separate startup failures from unsuccessful attempts. Never silently extend deadlines.

Retest platform changes independently. Review and version changed content with new release mappings. Roll back by selecting an approved release with original artifacts. Preserve past runs; never reuse benchmark results across releases.
