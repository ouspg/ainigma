# Rust CLI, content compiler and publisher

**Status — proposed migration for teaching and cyber range.** The
[published implementation choice](../../docs/src/content/docs/architecture/course-compiler/implementation.md)
currently recommends TypeScript. This plan proposes moving the CLI, content
compiler and publisher to Rust while keeping the
[course compiler's ownership and release rules](../../docs/src/content/docs/architecture/course-compiler.md).
Update those architecture pages when the decision is adopted.

## Goal

Give authors, developers, operators and coding agents one `ainigma` command.
Use the same compiler in local development, CI and publication. Derive the
website, published release and worker contract from the same task IDs,
points and stages. Give each consumer only the fields it needs.

```text
       Markdown / MDX                 track.toml / challenge.toml
       YAML frontmatter                       │
               └───────────────┬──────────────┘
                     Rust content compiler
                               │
                    Validated domain model
              ┌────────────────┼────────────────┐
       Public manifest    Publisher       Worker contract
              │                │                 │
            Astro          PostgreSQL      Artifact builder
```

Astro continues to render Markdown, MDX components and syntax-highlighted
previews. Browser code and Pulumi stay in TypeScript. The CLI invokes the
existing build, database and infrastructure tools through their supported
interfaces.

## Content ownership

| Information                                        | Authoritative source                                   |
| -------------------------------------------------- | ------------------------------------------------------ |
| Page titles, descriptions, ordering and navigation | Frontmatter                                            |
| Reading materials and presentation                 | Markdown and MDX                                       |
| Workspace placement and references to tasks        | Frontmatter                                            |
| Task identifiers, versions, points and stages      | TOML                                                   |
| Build instructions and runtime requirements        | TOML                                                   |
| Offering configuration, membership and progress    | PostgreSQL                                             |
| Release identity and digests                       | Deterministic compiler output registered in PostgreSQL |

### Resolve frontmatter against TOML

1. Discover authored `.md` and `.mdx` entries using the same exclusions and
   canonical IDs as [Astro's course collection](../../apps/web/src/content.config.ts).
   Parse the YAML frontmatter into typed course, page, week, task and reading
   records. Preserve the existing defaults and constraints in the
   [frontmatter schema](../../apps/web/src/lib/learning/course-frontmatter.ts).
2. Match `courseDefinitionKey` to `track_key`. Keep the directory slug,
   offering key and release ID distinct. Resolve each `workspaces[].taskKey`
   to a TOML task ID in that track. Validate navigation links separately so
   a second link to a task cannot add its points again.
3. Derive each mapped assignment's total using exact fractions. During
   migration, compare existing frontmatter points with that total and report
   mismatches. Remove redundant authored totals once consumers use the
   compiled value. Inventory pages without workspace mappings separately.
   Preserve their current display during migration and require an explicit
   task mapping before publishing a score for them.
4. Validate referenced assets, paths, workspace placement, stage definitions
   and runtime requirements. Report duplicate IDs, missing references and
   unsupported configurations with source paths and locations. Resolve
   runtime-aware MDX bindings statically using the same parsing semantics as
   the web app. Never execute authored JavaScript to discover a contract.
5. Produce a typed, participant-safe manifest for Astro and separate
   publication and worker records. Keep private build inputs, expected
   answers and credentials out of the web manifest. Accept standalone range
   contracts without requiring teaching pages.

The [Week 3 assignment](../../tracks/software-hardware-security/week-03/task-3-defeating-nx.mdx)
references `shellcoding-lab3-task-3a` and `shellcoding-lab3-task-3b`. The
[track contract](../../tracks/software-hardware-security/track.toml) assigns
each **½ point**. The manifest must show **1 point** for the page while
publication preserves both task IDs and their individual fractions.

## Rust workspace

| Proposed crate      | Responsibility                                                                 |
| ------------------- | ------------------------------------------------------------------------------ |
| `ainigma-cli`       | Own the `ainigma` executable, command routing, diagnostics and JSON output     |
| `ainigma-dev`       | Manage local services, build coordination, watching, readiness and cleanup     |
| `ainigma-contracts` | Define validated IDs, exact points, task and stage types, and TOML contracts   |
| `ainigma-compiler`  | Resolve frontmatter, assets and TOML into manifests and deterministic releases |
| `ainigma-publisher` | Publish releases and manage offerings through restricted PostgreSQL functions  |

Extract the shared TOML model from the
[artifact builder](../../crates/ainigma-artifact-builder/src/contract.rs).
Bring across the [publisher's validation and digest rules](src/track/task-contract.ts).
Keep teaching and range differences explicit. The artifact builder, ingress,
sandbox, external access worker and range API remain separate services.
Use the existing Cargo workspace and leave the excluded legacy
`crates/ainigma` executable separate.

### Database and frontend types

Use SQLx checked queries for the Rust publisher, with offline query metadata
verified against the appropriate local Supabase schema in CI. Validate RPC
payloads and database values at runtime. Use the existing restricted
publisher role. An offline content check needs no database credentials.

| Consumer                                  | Contract                                                                            |
| ----------------------------------------- | ----------------------------------------------------------------------------------- |
| Rust publisher, workers and API           | Rust domain types and SQLx                                                          |
| Content compiler                          | Rust domain types, independent of database access                                   |
| Teaching Astro frontend                   | Generated manifest types and generated Supabase types for direct database API calls |
| Range frontend                            | Generated API client                                                                |
| Pulumi and remaining TypeScript consumers | Generated database types wherever still referenced                                  |

Keep the current generated TypeScript database types until their consumers
no longer need them. Generate web-facing types from the public compiler
schema and check for drift in CI.

### Proposed dependencies

| Purpose                             | Rust dependency                                             |
| ----------------------------------- | ----------------------------------------------------------- |
| CLI and async execution             | `clap`, `tokio`                                             |
| Serialization and TOML              | `serde`, `serde_json`, `toml`                               |
| YAML frontmatter                    | Evaluate `serde-saphyr` against existing authoring fixtures |
| File watching                       | `notify`                                                    |
| PostgreSQL                          | `sqlx`                                                      |
| JSON Schema                         | `schemars`                                                  |
| Content digests                     | `sha2`                                                      |
| Source diagnostics and typed errors | `miette`, `thiserror`                                       |

## Proposed workflow

```sh
ainigma track check software-hardware-security
ainigma track build software-hardware-security
ainigma track diff software-hardware-security
ainigma track publish software-hardware-security --offering autumn-2026

ainigma dev start teaching
ainigma dev start range
ainigma dev watch
```

`track check` validates offline. `track build` writes deterministic local
artifacts. `track diff` reports changes without mutating the target.
`track publish` applies the validated release to the selected offering.
Publication, archival and infrastructure changes remain explicit operations.

The development supervisor coordinates both products through the
[existing local stack](../../infra/dev/README.md). Provide start, stop,
restart, build, watch, status, logs, diagnostics, testing and garbage
collection through one CLI. Share the managed Cargo cache across worktrees.
Keep runtime ownership separate, preserve databases on stop and retain the
last working binaries after a failed rebuild. Use Vite+ for web development
and Nix with Crane for release builds.

Expose the same results to humans and agents through text and versioned
`--json` output. Restrict unattended agents through the execution environment
and a limited supervisor interface. Keep remote publication and deployment
credentials outside the local lifecycle.

## Migration and acceptance checks

1. **Capture compatibility fixtures.** Record the current
   [CLI](CLI_DESIGN.md), [publisher](README.md) and
   [web manifest generator](../../apps/web/scripts/build-course-manifest.ts)
   outputs. Cover valid and invalid inputs, exit codes, task mappings,
   fractional points, serialized records and digests. Distinguish existing
   behavior from commands that are still placeholders.
2. **Share the Rust contracts.** Run the same teaching and range fixtures
   through the existing implementations and the extracted model. Preserve
   versioned digest inputs, including the historical `assignment` key.
   Verify that existing releases retain their identities.
3. **Compile offline.** Make `ainigma track check` validate a complete
   participant manifest without network or database access. Compare Rust
   output with the current generator, including the Week 3 split assignment.
   Build twice from identical inputs in different checkouts and compare
   artifact bytes. Test invalid references and private-data exclusion.
4. **Connect Astro and local development.** Switch the web app to the
   generated manifest after parity checks pass. Verify teaching and range
   startup, live edits, failed rebuild recovery, repeated starts and safe
   shutdown. Check that CLI and Compose builds reuse the same Rust artifacts.
5. **Migrate publication command by command.** Compare Rust and TypeScript
   against separate disposable databases initialized from identical fixtures.
   Verify database effects, authorization failures, rollback, idempotent
   retries and rejection of conflicting releases. Keep a single writer
   for each live offering. Preserve existing command names and behavior.
6. **Retire the TypeScript publisher.** Move remaining CLI functions,
   including dependency maintenance and inspection, under the Rust entry
   point. Preserve package-manager ownership of resolution and Pulumi
   ownership of deployment. Remove duplicate parsers and old entry points
   only after compatibility tests and all callers have moved.
