# CLI design

The CLI parses arguments directly into application commands whose types encode every valid choice.
Application handlers never receive parser option objects, boolean flag bags, or partially decoded
strings.

## Parse into domain variants

Model mutually exclusive choices as discriminated unions. Required payloads belong to the variant
that uses them:

```ts
type Input =
  | { readonly kind: "file"; readonly path: FilePath }
  | { readonly kind: "stdin"; readonly path?: never };

type Output =
  | {
      readonly kind: "human";
      readonly color: "auto" | "always" | "never";
      readonly pretty?: never;
    }
  | {
      readonly kind: "json";
      readonly pretty: boolean;
      readonly color?: never;
    };

type CheckCommand = {
  readonly kind: "check";
  readonly input: Input;
  readonly output: Output;
};
```

A type with independent optional `file`, `stdin`, `json`, `pretty`, and `color` fields is an
anti-pattern. It represents contradictory and incomplete commands. Optique combinators enforce the
grammar, Zod parses value boundaries, and the final mapping returns the domain command above.

## Generate the interface from the grammar

Define command names, options, descriptions, defaults, choices, help, completion, and version output
in the Optique program. Do not maintain separate help text. A grammar change and its generated help
therefore remain one change.

## Dependency update modes

Dependency update intent is one closed union:

```ts
type DependencyUpdateMode =
  | { readonly kind: "compatible.all" }
  | { readonly kind: "compatible.packages"; readonly packageNames: PackageNames }
  | { readonly kind: "major.interactive" }
  | { readonly kind: "major.packages"; readonly packageNames: PackageNames };
```

The grammar has these exact meanings:

| Arguments                            | Query and mutation scope | Major behavior                         |
| ------------------------------------ | ------------------------ | -------------------------------------- |
| `deps update`                        | every configured project | do not apply                           |
| `deps update --package NAME`         | `NAME` only              | do not apply                           |
| `deps update --major`                | every configured project | ask separately before each update unit |
| `deps update --major --package NAME` | `NAME` only              | apply without a prompt                 |

An approved major target replaces the compatible target for the same dependency; both must never be
placed in one update plan. `--package` scopes package-manager inspection as well as mutation.

The application layer passes exact `{ dependency, target }` plans to adapters. An adapter must not
reconstruct intent from flags or substitute a newly discovered version during application.

## Boundaries and reporting

Treat configuration, environment values, manifest contents, and subprocess output as untrusted.
Parse them before constructing domain values, and return expected failures as typed values. A
successful update is reinspected; a dependency still reported at a different current version is an
incomplete update.

Human and JSON output are projections of the same inventory, inspections, exact update plans,
post-update inspections, and abnormalities. Machine output must not embed complete resolution roots
inside every dependency record.
