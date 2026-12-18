# Ainigma

## Core Principles

Build secure-by-design systems that are clear, durable, and easy to maintain. Use KISS and Occam's razor as the driving principle: choose the simplest design that fully satisfies the correctness, security, and operational requirements.

- Prefer simple, explicit code over cleverness. Remove duplication when it clarifies ownership, but do not introduce abstractions without a concrete benefit.
- Make invalid states impossible to represent where practical. Use precise types, enums, validated constructors, and exhaustive handling instead of loosely related flags, strings, or optional fields.
- Treat external input as untrusted. Validate data at system boundaries, then operate on trusted domain types internally.
- Use zero-trust design across every boundary. Authenticate and authorize each interaction, grant least privilege, fail closed, isolate credentials, and do not trust a request merely because it originates from an internal network, host, or service. Never bypass or inject authentication for development convenience.
- Manage infrastructure and operational configuration as version-controlled infrastructure as code. Avoid undocumented manual state and configuration drift. Keep secrets encrypted or in an appropriate secret store—never plaintext in the repository.
- Design state-changing operations to be durable, idempotent, and safe to retry. Make ownership, recovery, and failure behavior explicit.
- Give each piece of durable state one authoritative owner. Treat queues, caches, manifests, inventories, and generated files as derived state unless explicitly designated otherwise.
- Bound all external and concurrent work. Use explicit timeouts, concurrency limits, backpressure, and cancellation; do not hold database transactions or locks across slow network, process, or VM operations.
- Make failure semantics explicit. Distinguish retryable, terminal, and invariant failures; never discard an error that can affect correctness. Best-effort behavior must be named and justified.
- Protect persistent data and resource identity. Database data, volumes, credentials, Pulumi resource identities, and externally visible contracts must not be replaced or destroyed implicitly.
- Keep generated artifacts deterministic and traceable to one source. Never edit generated output directly; provide a documented generator and verify generated-file drift in CI.
- Test invariants and boundaries rather than implementation details. Security, authorization, persistence, retry, recovery, and infrastructure lifecycle behavior require realistic integration tests where mocks cannot prove the contract.
- Consider correctness, security, performance, and operational cost together. Prefer efficient designs unless their maintenance cost outweighs the practical benefit.
- Keep each concept in one clear location and group related code together. Avoid duplicated policy, validation, constants, and configuration.
- After substantial changes, review the complete affected area for unnecessary complexity, existing reusable code, inconsistent application, and dead code.
- Prefer compile-time guarantees, but do not force runtime facts into misleading types. Values from users, files, networks, databases, cloud providers, and Pulumi outputs still require runtime validation.

## Collaboration

Before making large modifications, explain the intended steps and resolve material ambiguities with the user. Do not make consequential assumptions silently.

Within the agreed scope, work autonomously toward the best solution you can justify. Do not prematurely constrain the implementation to the first approach or to existing patterns when a better design is warranted.

After implementation and verification, always perform a separate Core Principles review. Re-evaluate the result against every principle above, apply any necessary simplification or correction, and check for reusable existing code, duplicated policy, inconsistent application, and dead code. This review is a required final implementation step, not part of the initial design pass.

## Subagent policy

Use parallel subagents for independent implementation tasks.

- Architecture: gpt-6.3-astra, max
- Backend implementation: gpt-6.3-astra, xhigh
- Frontend implementation: gpt-6.2-sol, xhigh
- Test implementation: gpt-6.2-sol, high
- Independent correctness review: gpt-6.3-astra, max
- Routine documentation: gpt-6-luna, medium

The primary agent owns integration and final verification.
Never silently substitute a requested model

## Development commands

Use **`./ainigma dev` from the repository root** for all local development, including subagent work. It selects the pinned environment and manages build caches. Do not invoke Nix, Cargo, Vite+, npm, test runners or linters directly, even inside a development shell. Translate older examples in package READMEs to the CLI.

- Start with `./ainigma dev help`. Run `./ainigma dev install` on a new checkout, after pulling changes or when dependencies change. Use `./ainigma dev doctor` to diagnose setup and cache use.
- Use `./ainigma dev check nix` to verify the development shell. To restore missing dependencies and verify them in one step, use `./ainigma dev repair nix`. If the daemon denies repair, report the missing paths to the store administrator.
- Use `./ainigma dev list` to see available recipes. Keep workflows in [the Justfile](infra/dev/justfile) and invoke them through `./ainigma dev` so they use the pinned tools and managed caches.
- Run the narrowest relevant checks while editing. Before handoff, check, lint and test the affected workspaces and build changed applications. For cross-workspace changes use `./ainigma dev check`, `./ainigma dev lint`, `./ainigma dev test` and `./ainigma dev build`. Database and end-to-end suites are separate.
- Use `./ainigma dev run SCRIPT [ARG...]` for existing package scripts or Vite+ tasks. For tools without a named command use `./ainigma dev exec [-C DIR] TOOL [ARG...]`. Keep recurring workflows in the CLI so everyone uses the same flags and caches.

| Work                      | Examples                                                                                                                       |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| Rust                      | `./ainigma dev check rust`, `./ainigma dev lint rust ainigma-range-api`, `./ainigma dev test rust ainigma-range-api standings` |
| JavaScript and TypeScript | `./ainigma dev check js apps/range-web`, `./ainigma dev lint js apps/range-web`, `./ainigma dev test js`                       |
| Astro                     | `./ainigma dev check range-web`, `./ainigma dev test teaching`, `./ainigma dev build docs`                                     |
| Pulumi                    | `./ainigma dev check pulumi`, `./ainigma dev test pulumi`. Preserve the package’s own test runner.                             |
| Range contracts           | `./ainigma dev generate openapi`, `./ainigma dev generate client`, `./ainigma dev check client`                                |
| CLI and cache policy      | `./ainigma dev lint cli`, `./ainigma dev test cli`                                                                             |

### Build caches and releases

- Reuse the managed Cargo cache across commands and workers. Astro builds use separate output directories per checkout and site. Do not override build directories, bypass cache locks, clean between runs or put build outputs in the checkout. Use `./ainigma dev gc` for explicit maintenance. See [local development](infra/dev/README.md) for limits and paths.
- Build release outputs through `./ainigma dev build nix packages.<system>.<worker>` and `./ainigma dev build nix checks.<system>.{clippy,fmt,rust-toolchain}`. Keep the flake’s single shared crane dependency derivation per system. The headless stack’s container builds are only for local iteration.
- Rust follows the `nixpkgs-unstable` input. Keep `rust-toolchain.toml` in sync and deployment and runtime packages on the pinned stable channel.

## Local server for Astro

Always assume that the local server is already running and don't try to start, restart or stop it. Ask the user if something is not working or there is a reason for restarting, or if it actually is not running.

When operating with learner facing web and Astro, see `apps/web/AGENTS.md`.

## Supabase

Supabase database management is based on schemas.

- See https://supabase.com/docs/guides/local-development/declarative-database-schemas
- Edit the declarative schema files. Never handwrite migrations. Generate them with `./ainigma dev run supabase:schema:sync` or `./ainigma dev run range:supabase:schema:sync`.
- There are two Supabase projects. Ainigma (`supabase/`) loads core and teaching. The cyber range (`cyber-range/supabase/`) reads `supabase/schemas/core/` directly and has its own database and migrations. Teaching and range may reference core. Core stays independent of both. See `supabase/schemas/README.md`.
- Edit shared SQL in `supabase/schemas/core/`. A core change needs a CLI-generated migration in both projects. Verify with `./ainigma dev test db` and `./ainigma dev test range-db`. Generate the range roles with `./ainigma dev run supabase:sync-range`. Range resets run without seed data. Tests create their fixtures inside transactions and roll them back.
