---
title: Implementation choice
description: The TypeScript CLI, native MDX parser, and Rust worker contract boundary.
---

## Recommendation

Implement the new `ainigma` compiler/developer CLI in **strict TypeScript on Node**, using the
existing npm workspace and Vite Plus. Keep workers and any future custom backend in Rust. This is
the recommended long-term implementation, not an interim version scheduled for a Rust rewrite.
Implementation progress remains in the [course compiler plan](../course-compiler.md).

Start with one workspace package, such as `packages/publisher`, containing a thin CLI and reusable
modules for course compilation, dependency maintenance, inspection, and eventual deployment.
Keep parsing/validation separate from filesystem, process, and API access. The Astro adapter should
reuse the extraction module without importing operational commands or privileged credentials.

There is no new CLI implementation yet. Do not extend the legacy Rust task-generation executable
or introduce a custom Rust/TypeScript bridge as a prerequisite for the first feature.

## Why this choice

The expected environment already has Node/npm and Vite Plus. A standalone native distribution is
therefore not a deciding requirement. TypeScript can directly reuse the web application's Sätteri
API and extraction logic, integrate with Pulumi, and consume deployment diagnostics. External npm,
Cargo, Deno, and Nix commands remain responsible for their own resolution and execution.

Sätteri performs parsing in Rust, including Oxc-based MDX expression parsing. Using its typed
JavaScript API does not require implementing a JavaScript parser or a separate full AST pipeline.
Rust APIs also exist; this choice is about sharing the authoring integration, not a claim that Rust
cannot parse MDX. See [Sätteri](https://satteri.bruits.org/docs/).

Rust offers stronger ownership, numeric-type, and compile-time invariants, plus direct reuse of
Rust validation code. Strict TypeScript does not provide equivalent guarantees. A Rust compiler
would be reasonable, but those benefits do not outweigh maintaining a separate course-authoring
integration for the current contract-checking and API/tool-orchestration workload. Roughly twenty
courses is not a useful performance threshold: measure source volume, custom analysis, and build
time instead. Native parser performance does not guarantee that our own analysis is fast.

Keep Rust authoritative for worker behavior. A shared wire format is needed regardless of the CLI
language because released courses, deployed workers, and future backends evolve independently.
Nix integration and an optional agent SDK do not determine this language choice.

## Type checking and runtime validation

Target TypeScript 7 for the new package, with a pinned, tested Vite Plus/toolchain combination.
Existing Astro and other workspace tools should retain their supported versions until separately
verified; this decision does not require a repository-wide TypeScript upgrade. TypeScript 7's
native implementation speeds up type checking, not the emitted application's runtime execution.
See the [TypeScript 7 announcement](https://devblogs.microsoft.com/typescript/announcing-typescript-7-0/).

- Enable `strict`, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`, and exhaustive handling
  of discriminated unions. Use type-aware linting for unsafe values and unhandled promises.
- Treat frontmatter, JSON, API responses, subprocess output, and agent arguments as `unknown` until
  validated. Do not use `as` assertions or non-null assertions to bypass a boundary check.
- Reuse Vite Plus formatting, linting, tests, and type checks. Verify `typeAware` and `typeCheck` are
  enabled; transpilation alone is not a type check. See [Vite Plus checks](https://viteplus.dev/guide/check).
- Define deterministic numeric and serialization rules before hashing artifacts. Reject unsafe
  JavaScript integers; encode wider identifiers/counters explicitly rather than rounding them.
- Test malformed input, unsupported contract versions, compiler/web extraction parity, stable
  digests, partial API failure, interrupted updates, and idempotent retries.

Keep dependencies deliberate. Reuse existing parsers and a well-maintained schema validator rather
than writing custom YAML, JSON Schema, or semver implementations to reduce the package count. Do
not add a second task runner, package manager, or compiler plugin framework without a concrete need.

## Contract ownership

Rust worker releases should export versioned capability/component contracts derived from their
source types, including configuration and output schemas. The TypeScript compiler consumes those
artifacts; it must not maintain a second handwritten version of the worker schema. Schemars is the
intended Rust schema exporter. See [Schemars](https://docs.rs/schemars/latest/schemars/).

JSON Schema does not express every semantic rule. If validation needs executable Rust logic,
expose a narrowly scoped validator owned by the worker contract implementation; do not translate
that rule into a second implementation. Test accepted and rejected fixtures across the boundary,
including serialization and contract-version changes. Such a validator does not require moving
the developer CLI into Rust.

Course artifacts and diagnostic reports expose versioned domain data, not Sätteri internals or
language-specific classes. Keep worker build identity distinct from advertised capability versions.
The trusted platform still checks admission, course-wide version consistency, leases, and
authorization. Neither compiler language makes a client-produced artifact inherently trustworthy.

## Optional agent integration

An agent is a consumer of the same tested commands or library interface used by humans and CI.
Compilation, validation, publishing, and inspection must work without an LLM, model credentials,
or an AI SDK dependency. Machine-readable diagnostics should contain evidence and stable error
codes so an agent does not need to interpret terminal formatting.

For opinionated development workflows, start with a project-local Pi extension if Pi is selected.
Its SDK is only needed when owning a custom interface or session lifecycle becomes a requirement.
Keep the integration optional and separate from the compiler package. Pi extensions run with the
process's permissions; approval prompts and project instructions are not isolation. Use restricted
credentials and real sandboxing for unattended work. See [Pi extensions](https://pi.dev/docs/latest/extensions)
and [Pi security](https://pi.dev/docs/latest/security).
