# Range implementation status

## Implemented backend

The range API publishes catalogs registered by the artifact builder, manages operator and agent credentials, starts and closes runs, accepts submissions and snapshots, reports activity and standings, and issues ingress tickets. The operator console and TypeScript client use the Rust API; the reverse proxy delegates target authorization to ingress. Core SQL is authored in the root Supabase project and loaded by the separate range database, which adds the range module. See the [API contract](../../crates/ainigma-range-api/README.md), [range schema](../supabase/schemas/range/README.md), and [generic local backend runner](../../infra/dev/README.md).

The artifact builder loads schema 3 TOML and snapshots only the files declared by its tasks, including each shell entrypoint. It fingerprints and registers that complete catalog for its process generation. Publication does not build task images. A target request creates leased generation work; the builder builds the image, registers verifiers, and commits the private local image ID. Each generation's private inputs are included in its own image layer. First publication requires an authorized builder with a current registration. A new run also requires a live sandbox and an enabled route from a live ingress process. Workers report every 10 seconds and the database treats a report older than 35 seconds as stale.

## Test evidence

| Test                                                                     | What it exercises                                                                                                                                         |
| ------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Range database tests](../supabase/tests/)                               | Disposable database fixtures for registration, publication, lifecycle, authorization and schema boundaries.                                               |
| [Range end-to-end fixture](../tests/e2e/evaluation.test.mjs)             | Isolated database and worker stack, Auth and TOTP, TOML catalog publication, agent requests, on-demand build, ingress, scoring, cancellation and cleanup. |
| [Public challenge fixture](../tests/challenges/http/challenge.toml)      | Four public tasks used by platform tests. No private challenge samples or model provider are required.                                                    |
| [Worker database tests](../../crates/ainigma-artifact-builder/README.md) | Builder contract, source snapshotting and lease behavior.                                                                                                 |

Run the commands in the [range README](../README.md#run-the-local-fixture). The local stack uses rootless Podman and does not require VMs or an inference provider. Synthetic fixture measurements do not support model comparisons.

## Remaining acceptance work

| Area                  | Remaining work                                                                                                                                                                                  |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Evaluation integrity  | Add frozen plans, variants, repetitions and holdout policy; make run ownership recoverable across processes; retain failed and missing trials in reports.                                       |
| Reproducible evidence | Verify model identity, tool coverage and intervention records, and support independent reconstruction from durable evidence. Fixture counters are not measured model outcomes.                  |
| Deployment            | Validate production provisioning, upgrades, retained artifacts, worker restart, database restore and cleanup failure recovery. The disposable fixture does not establish production operations. |
| Challenge coverage    | Add reviewed challenge implementations and matched controls before drawing conclusions about vulnerability coverage.                                                                            |
| Operator workflow     | Add remaining draft, preview, archive, assistance, audit and health workflows, and accessible results without JavaScript.                                                                       |
