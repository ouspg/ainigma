---
title: Dependency updates
description: The compiler workflow for finding, applying, and reviewing dependency updates.
---

Dependency maintenance is the first compiler feature that should operate across the whole
repository. It must find updates in every application and, later, in infrastructure and worker
projects, while keeping the package manager that owns each project responsible for resolution.

For dependency maintenance, the CLI is an orchestrator and reporter. It must not reimplement npm,
Cargo, Deno, or Nix resolution. The [implementation choice](implementation.md) uses TypeScript,
Node, and the repository's existing Vite Plus tooling.

## Required behavior

The dependency update command must:

- discover all supported project roots from the repository;
- identify the package manager and lockfile for each root;
- scan for conventional dependency definitions not yet assigned to a supported project root;
- run the package manager's official outdated/update commands where available, and report missing
  inspection capabilities explicitly;
- report the project, package, old version, compatible new version, and latest version;
- apply only semver-compatible updates within existing manifest ranges by default; ecosystems
  without semver constraints need an explicit update policy;
- report available major updates without applying them;
- keep each project's manifest and lockfile changes together;
- run the relevant checks after updates;
- produce a non-zero result when discovery, updating, or verification fails.

The command must be safe to repeat. If no dependency changed, the second run must report no work
without modifying unrelated files.

Dependency updates change development inputs, not published courses. They must not repin a course's
worker build, switch its active release, or deploy infrastructure. Those are separate reviewed
operations even when the updated dependency belongs to a worker or the compiler itself.

## Dependency-definition discovery

The compiler must scan the checked source tree for common dependency manifests and lockfiles. A
recognized file is either assigned to a managed project or reported as an **untracked dependency
definition**. “Untracked” here means untracked by the compiler's dependency inventory, not by Git.
It is a warning for maintainers to classify the project; the compiler must not update that file.

Initial discovery candidates include:

| Ecosystem       | Manifests and lockfiles to recognize                                                         |
| --------------- | -------------------------------------------------------------------------------------------- |
| Node.js         | `package.json`, `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `bun.lock` / `bun.lockb` |
| Rust            | `Cargo.toml`, `Cargo.lock`                                                                   |
| Deno            | `deno.json`, `deno.jsonc`, `deno.lock`                                                       |
| Python          | `pyproject.toml`, `requirements*.txt`, `uv.lock`, `poetry.lock`, `Pipfile.lock`              |
| Go              | `go.mod`, `go.sum`                                                                           |
| Ruby            | `Gemfile`, `Gemfile.lock`                                                                    |
| Java and Kotlin | `pom.xml`, `build.gradle`, `build.gradle.kts`, Gradle lockfiles                              |
| .NET            | `*.csproj`, `*.fsproj`, `packages.lock.json`                                                 |
| Nix             | `flake.nix`, `flake.lock`                                                                    |

The scanner must ignore generated dependency directories such as `node_modules`, `target`, and
vendor/cache directories. It reports a path and the file type, for example:

```text
Untracked dependency definition: infra/example/pyproject.toml (Python)
```

Adding an adapter for a newly discovered ecosystem is a deliberate compiler change. It must define
the authoritative package-manager command, update behavior, lockfile expectations, and verification
command before the definition changes from untracked to managed.

## Command boundary

`ainigma` is the planned compiler and developer/operator tool. Its initial command areas are:

```text
ainigma course …          # course validation and release
ainigma deps …            # repository dependency maintenance
```

Dependency updates are neither a `dev` subcommand nor a generic `project` command. They are a
first-class compiler operation over the repository's declared dependency graph. Course operations
must remain independent: archiving an offering must not upgrade dependencies or change
infrastructure.

When the CLI actually owns infrastructure planning and deployment, add explicit deployment commands:

```text
ainigma deploy check/plan/apply
```

Read-only deployment diagnostics belong to the proposed `ainigma inspect` command, described in
[Runtime inspection](runtime-inspection.md). These are command boundaries, not separate services;
none of the new CLI commands is implemented yet.

There is no `workspace`, `infrastructure`, or `platform` namespace before it has distinct behavior.
An aggregate deployment operation belongs under `deploy`, where its side effects are explicit.

## Proposed commands

```text
ainigma deps check                         # inspect all projects; no changes
ainigma deps update                        # apply compatible updates
ainigma deps check --project apps/web
ainigma deps check --major                 # report major updates; never apply them implicitly
ainigma deps check --json                  # stable machine-readable report
ainigma deps update --json                 # stable machine-readable update result
```

`update` may apply patch and minor versions allowed by the existing manifest ranges. A major
version requires an explicit, separately reviewed action, even if a broad range would allow it.
Before 1.0, a minor increment may also be incompatible; use the package manager's compatibility
rules rather than treating every minor update as safe. Prereleases and changes outside a pinned
range are not implicit upgrades. The report must distinguish:

```text
compatible:  old -> wanted
major:       current -> latest
```

Here, `wanted` means the newest version allowed by the declared range, while `latest` means the
registry's designated latest release. npm exposes this distinction through `npm outdated`; its
`latest` dist-tag need not be the highest version number. Deno's `deno outdated` distinguishes
`Update` from `Latest` similarly. Preserve each manager's meaning rather than inventing a second
resolver. A newer release outside the range may be pinned, prerelease, or incompatible before 1.0,
not necessarily a numeric major update.

Requested `wanted` versions are not proof of the resolved result. Report actual old/new locked
versions after an update, including transitive changes. Distinguish installed, locked, wanted,
and latest values where they differ. A check without access to version data must report unknown or
failed inspection, not "up to date"; an outdated-result exit status is not itself a command failure.

## Initial project inventory

| Project                           | Files                                 | Current manager | First command boundary                               |
| --------------------------------- | ------------------------------------- | --------------- | ---------------------------------------------------- |
| repository JavaScript workspace   | `package.json`, `package-lock.json`   | npm             | root workspace-aware commands                        |
| learner web app                   | `apps/web/package.json`               | npm workspace   | selected workspace or root command                   |
| documentation site                | `docs/package.json`                   | npm workspace   | selected workspace or root command                   |
| infrastructure app                | `infra/pulumi/package.json`           | npm workspace   | selected workspace or root command                   |
| design tokens package             | `packages/design-tokens/package.json` | npm workspace   | selected workspace or root command                   |
| Rust workspace                    | `Cargo.toml`, `Cargo.lock`            | Cargo           | workspace metadata and lockfile                      |
| Supabase functions                | `supabase/functions/deno.json`        | Deno            | recursive Deno workspace support, when configured    |
| NixOS deployment and worker image | `flake.nix`, `infra/nix/`             | Nix             | recognize now; updates require a defined Nix adapter |

The inventory is explicit at first. Later, discovery can recognize additional project roots, but a
new root must be visible in the compiler report before it can be updated automatically.

Workspace members can share one lockfile. Group updates by their package-manager resolution root;
do not run concurrent independent updates against the same lockfile. Selected-project reports must
still identify effects on other workspace members. Until an adapter exists, known definitions stay
reported as untracked by the updater.

## Package-manager boundaries

### npm

Use the repository root workspace configuration. The read-only discovery operation is equivalent to
`npm outdated --json` with workspace selection. Compatible updates use `npm update` with the
appropriate workspace selection; major versions remain report-only. npm's `wanted` version is the
newest version satisfying `package.json`, while `latest` may be outside that range.
The adapter must enforce the update policy above; `npm update` alone is not a blanket guarantee
against a major update when a manifest contains permissive ranges.

### Cargo

Use `cargo metadata --format-version 1 --locked` for discovery without lockfile updates and
`cargo update` for the explicit update operation. Cargo does not provide an official `outdated`
command with the same compatible/latest table, so the first Cargo implementation should report
lockfile and manifest state conservatively and should not add a third-party updater as an implicit
dependency. Missing or outdated lockfiles fail locked discovery; do not silently repair them.
The adapter therefore exposes inspection and verification, but not automatic compatible updates.

### Deno

Use `deno outdated` for discovery and `deno outdated --update` for compatible updates. Use
`--recursive` when the functions tree is configured as a Deno workspace. Do not use
`--update --latest` as part of the default update operation.

### Nix

Recognize each `flake.nix`/`flake.lock` pair independently. Delegate lock resolution to Nix and make
any lockfile update explicit. Flake inputs may follow branches, tags, or exact revisions rather
than semver ranges: advancing a branch is not a compatibility guarantee, and updating a lock does
not automatically choose a newer release tag. Report old/new references, revisions, and hashes;
require a defined input policy and validation before enabling automatic Nix updates. Lock updates
must not activate a NixOS generation or replace running worker images.
The adapter exposes reference inspection only until that policy exists.

## Report format

The human output should be easy to review and the machine output should be stable:

```text
Project: apps/web (npm)
  astro       7.2.6 -> 7.2.7       compatible
  react       19.2.8 -> 19.3.0     compatible
  vite-plus   0.3.0 -> 1.0.0       major available
```

Each machine-readable record should include at least:

```json
{
  "project": "apps/web",
  "manager": "npm",
  "package": "astro",
  "current": "7.2.6",
  "wanted": "7.2.7",
  "latest": "7.2.7",
  "classification": "compatible",
  "manifest": "apps/web/package.json",
  "lockfile": "package-lock.json"
}
```

The examples are illustrative, not current registry observations. The exact schema is still a
TODO. Once chosen, it becomes part of the compiler's stable output contract, including unsupported
or unknown results and actual resolved changes.

## Current TODO

- [x] Recommend TypeScript/Node and the `ainigma` executable name; see [Implementation choice](implementation.md).
- [x] Create the compiler workspace package and CLI entry point.
- [ ] Define project-root discovery and the supported-manager inventory format.
- [ ] Implement scanning and reporting of untracked dependency definitions.
- [ ] Exclude generated dependency directories from the scanner.
- [ ] Implement read-only npm workspace discovery with JSON output.
- [ ] Normalize npm's `current`, `wanted`, and `latest` fields into the report format.
- [ ] Add selected-project filtering without changing discovery results.
- [ ] Implement compatible npm updates and capture changed manifest/lockfile paths.
- [ ] Run project-specific checks after an update and preserve their diagnostics.
- [ ] Add Cargo workspace discovery through `cargo metadata`.
- [ ] Define the conservative Cargo report before adding any non-official tooling.
- [ ] Add Deno discovery for `supabase/functions`.
- [ ] Add fixtures for compatible, major-only, pinned, workspace, and failed-update cases.
- [ ] Cover pre-1.0, prerelease, broad-range, shared-lockfile, and unavailable-registry cases.
- [ ] Make `update` refuse dirty or ambiguous project state unless explicitly overridden.
- [ ] Preserve pre-existing edits and report partial failures; an override must never discard user
      changes. Test updating the CLI's own dependencies without breaking the running operation.
- [ ] Add a stable machine-readable report schema.
- [ ] Add CI mode that checks for compatible updates without modifying the worktree.
- [ ] Extend discovery to worker and infrastructure projects as they become independently
      versioned.
- [ ] Define Nix input update policy and validation before enabling its update adapter.

## Current status

The CLI grammar and manager-neutral dependency-update contracts exist. They model inspection,
compatible-only update policy, resolved before/after reports, and manager abnormalities. No package
manager adapter executes dependency inspection or updates yet. The first executable slice is
read-only npm discovery across the current workspace, followed by verification before applying any
changes.

## Official command references

- [npm outdated](https://docs.npmjs.com/cli/v12/commands/npm-outdated/)
- [npm update](https://docs.npmjs.com/cli/v12/commands/npm-update/)
- [Cargo update](https://doc.rust-lang.org/cargo/commands/cargo-update.html)
- [Cargo metadata](https://doc.rust-lang.org/cargo/commands/cargo-metadata.html)
- [Deno outdated](https://docs.deno.com/runtime/reference/cli/outdated/)
- [Nix flake update](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-flake-update.html)
