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

<!--VITE PLUS START-->

# Using Vite+, the Unified Toolchain for the Web

This project is using Vite+, a unified toolchain built on top of Vite, Rolldown, Vitest, tsdown, Oxlint, Oxfmt, and Vite Task. Vite+ wraps runtime management, package management, and frontend tooling in a single global CLI called `vp`. Vite+ is distinct from Vite, and it invokes Vite through `vp dev` and `vp build`. Run `vp help` to print a list of commands and `vp <command> --help` for information about a specific command.

Docs are local at `node_modules/vite-plus/docs` or online at https://viteplus.dev/llms.txt for the latest shortcut.

## Built-in Commands vs Scripts

`vp <name>` runs a built-in command. `vp run <name>` runs a `package.json` script or a `vite.config.ts` task. Scripts cannot overwrite built-ins, so `vp dev` and `vp run dev` may do different things. Check `package.json` and `vite.config.ts` first, and run `vp run <name>` when the project defines a script or task with that name.

## Tool Versions

Run `vp toolchain` to show versions and relationships in the active Vite+
release. Add a tool name to select part of the graph. For example, run
`vp toolchain vite`. Use `--global` to ignore the local `vite-plus` package. Use
`vp why <package>` to show the package-manager dependency graph.

## Review Checklist

- [ ] Run `vp install` after pulling remote changes and before getting started.
- [ ] Run `vp check` and `vp test` to format, lint, type check and test changes.
- [ ] Check if there are `vite.config.ts` tasks or `package.json` scripts necessary for validation, run via `vp run <script>`.
- [ ] If setup, runtime, or package-manager behavior looks wrong, run `vp env doctor` and include its output when asking for help.

<!--VITE PLUS END-->

Vite Plus applies to every TypeScript and JavaScript workspace, including `infra/pulumi`. Run Pulumi's package-specific and integration tests through `vp run`; do not migrate their existing runner solely for toolchain uniformity.

## Rust

Reproducible Rust builds, checks and deployments run through the flake with crane. One dependency derivation per system is shared by every crate and keyed only by the manifests, `Cargo.lock` and the toolchain, so crate source edits never rebuild the dependency graph.

- Use `nix develop` (or direnv) for the local edit loop. It points `CARGO_TARGET_DIR` outside the repository and never redirect it back into the checkout. Whenever you run code, run it with `nix develop`
- In the final release, `nix build .#packages.<system>.<worker>` and `nix build .#checks.<system>.{clippy,fmt,rust-toolchain}` are the supported commands. Do not add a second Rust build path, such as `rustPlatform.buildRustPackage`. The only exception is the headless dev stack in `infra/dev`, whose container cargo build serves local iteration and never produces deployed binaries.
- The Rust toolchain follows the `nixpkgs-unstable` input; deployment and runtime packages stay on the pinned stable channel. `rust-toolchain.toml` mirrors that toolchain, and the `rust-toolchain` check fails when the two drift apart.

## Local server for Astro

Always assume that the local server is already running and don't try to start, restart or stop it. Ask the user if something is not working or there is a reason for restarting, or if it actually is not running.

When operating with learner facing web and Astro, see `apps/web/AGENTS.md`.

## Supabase

Supabase database management is based on schemas.

- See https://supabase.com/docs/guides/local-development/declarative-database-schemas
- NEVER manually add new migrations when working with Supabase. Only modify the existing schema files. Migrations are generated by the Supabe CLI.
- There are two Supabase projects. Ainigma (`supabase/`) loads core and teaching. The cyber range (`cyber-range/supabase/`) reads `supabase/schemas/core/` directly and has its own database and migrations. Teaching and range may reference core. Core stays independent of both. See `supabase/schemas/README.md`.
- Edit shared SQL in `supabase/schemas/core/`. A core change needs a CLI-generated migration in both projects. Verify with `vp run supabase:test` and `vp run range:supabase:test`. Generate the range roles with `vp run supabase:sync-range`. Range resets run without seed data. Tests create their fixtures inside transactions and roll them back.
