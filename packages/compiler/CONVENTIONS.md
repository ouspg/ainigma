# Type modeling conventions

The working principle is **make illegal states unrepresentable, then parse at the edges**.
Model domain invariants in types, and parse untrusted data when it enters the program. Keep domain
types narrow, derive related types from one source of truth, and make expected failures explicit.

TypeScript uses structural typing and permits some unsound operations. These conventions catch
mistakes during development; runtime validation and tests establish guarantees that types cannot.
We need to avoid unsound operations as much as possible.

## Runtime and enforcement

Compiler-enforced rules live in [tsconfig.json](./tsconfig.json). CI must run the workspace's pinned
TypeScript compiler against that configuration.

Relative imports must name the actual source file Node will execute. A `.js` specifier can
type-check against a `.ts` file without being loadable when running sources directly. See
[Node's TypeScript support](https://nodejs.org/docs/latest-v24.x/api/typescript.html).

Require type-aware linting as a separate CI check. Use
[`strictTypeChecked`](https://typescript-eslint.io/users/configs/) or equivalent rules covering
explicit `any`, unsafe assignments/calls/returns, floating or misused promises, and non-null
assertions. Enable `switch-exhaustiveness-check` explicitly. Pin compatible compiler and lint
versions, and run runtime tests on the supported Node version.

## 1. Literal unions are the default

Model a closed set of values as a union of string literals. They narrow, serialize, diff, and log
without transformation, and they survive JSON round-trips as-is.

```ts
type CheckSeverity = "error" | "warning" | "info";
```

Parsing a JSON string still requires validation before it can be treated as a member of the union.

## 2. Named values: `as const` plus `satisfies`

When values need names, define one `as const` object and derive the type from it. `as const` preserves
literal values and gives object literals readonly properties; `satisfies` checks assignability
without replacing the expression's inferred type with a broad annotation. Neither freezes objects
at runtime.

```ts
const COMMANDS = {
  course: "Validate, build, diff, test, and publish course releases",
  deps: "Inspect and update repository dependency versions",
  inspect: "Diagnose published releases, workers, and queues",
} as const satisfies Record<string, string>;

type CommandName = keyof typeof COMMANDS;
```

A CLI entry-point map tied to the same union makes completeness a compile-time property. Each
entry point parses `argv` into a validated domain command before calling its application handler:

```ts
const CLI_ENTRIES = {
  course: runCourse,
  deps: runDeps,
  inspect: runInspect,
} as const satisfies Record<CommandName, (argv: readonly string[]) => Promise<number>>;
```

Use a finite key union for complete mappings. `Record<string, T>` checks values but cannot catch
misspelled domain keys. Here `COMMANDS` owns the command names; if a wire contract already defines
them, derive the union from that contract instead. Derive value unions with
`(typeof VALUES)[keyof typeof VALUES]` when the values, rather than the keys, define the domain.

`satisfies` is not a general exact-object check: surplus properties can arrive through existing
variables or spreads. Reject unknown fields at runtime when the input contract is closed.

## 3. Variants with payloads: discriminated unions

Use discriminated unions for parse results, diagnostics, and command payloads. A literal `kind`
(or `type`/`status`) identifies the variant. Put required payloads on that variant and keep parsed
data readonly.

```ts
type ParsedCommand =
  | { readonly kind: "course.check"; readonly target?: string }
  | { readonly kind: "course.build"; readonly outputDir: string }
  | { readonly kind: "deps.update"; readonly projects: readonly string[] };

function assertNever(value: never): never {
  throw new Error("Unhandled variant", { cause: value });
}

function describeCommand(command: ParsedCommand): string {
  switch (command.kind) {
    case "course.check":
      return `Check ${command.target ?? "all courses"}`;
    case "course.build":
      return `Build into ${command.outputDir}`;
    case "deps.update":
      return `Update ${command.projects.join(", ")}`;
    default:
      return assertNever(command);
  }
}
```

Passing the remaining variant to `assertNever` makes a newly added, unhandled case fail type
checking. An expression such as `command satisfies never` can also check exhaustiveness; keep a
runtime guard where unexpected values could arrive. Reuse one exhaustiveness helper.

Structural typing still permits unrelated extra fields. When the presence of a particular field
is invalid for a variant, prohibit it with `field?: never`, as in `Result` below.

## 4. Branded types for identity and units

Use brands where structural typing is too permissive: identifiers, digests, paths, and numeric
units that must not be interchanged. Export the canonical schema or validating constructor and its
domain type together. The following example assumes the schema owns the brand; supply the canonical
format check as `isCourseDefinitionKey`.

```ts
import { z } from "zod";

const courseDefinitionKeySchema = z
  .string()
  .refine(isCourseDefinitionKey)
  .brand<"CourseDefinitionKey">();

type CourseDefinitionKey = z.output<typeof courseDefinitionKeySchema>;
```

In Zod 4, `.refine()` does not narrow the output type, even with an explicitly typed predicate;
`.brand()` adds identity after the schema's checks. See the
[Zod migration guide](https://zod.dev/v4/changelog#refine).

Reuse an existing canonical brand when one already exists. A Zod brand and a custom `unique symbol`
brand are different types; do not define both for the same identity. A custom brand may require one
audited assertion in its owning constructor, after validation, with tests for rejected inputs.
Application callers must use the constructor. Domain operations producing branded units must
establish or preserve the relevant invariants too.

Brands have no runtime marker. A branded string is assignable to `string`, and operations such as
concatenation can lose its brand. There is no required "unwrap" operation, and data returning through
JSON or another untrusted boundary must be parsed again.

## 5. Standard Schema at every boundary

Frontmatter, JSON, API responses, subprocess output, environment variables, and agent arguments are
untrusted. Receive unknown data as `unknown`, including results from APIs such as `JSON.parse` whose
declarations return `any`. Validate and normalize at entry, then pass the resulting domain value
into application logic. Exposing raw CLI option objects as application command types is an
anti-pattern. Follow [the CLI design](./CLI_DESIGN.md) to return validated commands directly.

```ts
const frontmatterSchema = z
  .strictObject({
    title: z.string().min(1),
    courseDefinitionKey: courseDefinitionKeySchema,
  })
  .readonly();

type Frontmatter = z.output<typeof frontmatterSchema>;
```

This example is a closed authoring contract: unknown fields are errors. Choose unknown-field,
coercion, and defaulting behavior explicitly for each boundary; evolving API contracts may allow
additional fields. Zod's ordinary `z.object()` strips unknown fields. Use `.safeParse()` for expected
validation failures and translate issues into stable domain errors.

Derive parsed types from schema outputs. `z.infer` is equivalent to `z.output`; `z.input` describes
accepted inputs, which can differ after defaults, coercion, or transformations. Use the returned
parsed value, not the original input.

Public helpers intended to accept different validators should preserve output inference through
the [Standard Schema](https://standardschema.dev/schema) interface. For example, a shared adapter
can accept synchronous and asynchronous validators without an assertion:

```ts
import type { StandardSchemaV1 } from "@standard-schema/spec";

async function validateInput<Output>(
  schema: StandardSchemaV1<unknown, Output>,
  input: unknown,
): Promise<StandardSchemaV1.Result<Output>> {
  return await schema["~standard"].validate(input);
}
```

Keep concrete schema types at declarations; annotating a schema as bare `StandardSchemaV1` erases
its useful input/output types to `unknown`. The calling domain boundary maps the adapter's issues
to its own error codes. The common interface does not guarantee identical behavior across libraries.

Raw JSON Schema needs a validator implementing this interface before it can be passed to such a
helper. [Standard JSON Schema](https://standardschema.dev/json-schema) is a separate interface for
JSON Schema conversion; it does not provide validation.

## 6. JSON Schema for generated contracts

Worker contracts originate in Rust and are emitted as JSON Schema by Schemars. Derive TypeScript
wire types and runtime validation from that same versioned artifact:

1. Generate TypeScript declarations with a generator that supports the schema's dialect and
   keywords, such as [json-schema-to-typescript](https://github.com/bcherny/json-schema-to-typescript).
2. Compile the same schema with the appropriate [Ajv](https://ajv.js.org/guide/typescript.html)
   validator, resolving its references and explicitly configuring formats and validation behavior.
   Compile validators once and reuse them.
3. Keep generation deterministic and idempotent. CI must regenerate checked-in artifacts and fail
   on drift, and test accepted and rejected fixtures across the Rust/TypeScript boundary.

Generating contract artifacts is separate from transpiling application sources. Do not manually
maintain a second wire interface or schema. Runtime JSON cannot create new static TypeScript types;
runtime-loaded schemas validate to `unknown` unless a known generated contract supplies the type.

[`json-schema-to-ts`](https://github.com/ThomasAribart/json-schema-to-ts) is a static inference tool,
not a runtime validator, and requires literal schema types. An ordinary JSON import does not
preserve everything it needs. `ajv.compile<T>(schema)` alone does not prove that the supplied schema
describes `T`; derive `T` from the same artifact and test that integration.

Fixtures must cover the contract's unions, references, unknown fields, optional versus nullable
properties, and numeric limits. Define a lossless wire representation for integers outside
JavaScript's safe integer range. Constraints such as formats and numeric bounds require runtime
checks even when a generated TypeScript type is only `string` or `number`.

## 7. Expected failures are values at boundaries

Return expected input, filesystem, network, and subprocess failures as explicit results with stable
machine-readable codes. Adapt throwing or rejecting dependencies at their boundary. Preserve
unexpected failures as internal errors at the CLI's final error handler. Do not misclassify every
caught exception as invalid input. Map codes to diagnostics and exit codes consistently.

```ts
type Result<T, E> =
  | { readonly ok: true; readonly value: T; readonly error?: never }
  | { readonly ok: false; readonly error: E; readonly value?: never };

type CheckError = {
  readonly code: "frontmatter.invalid";
  readonly location: SourceLocation;
  readonly message: string;
};
```

Use `?: never` to make success and failure payloads mutually exclusive, even when a result comes
through an intermediate variable.

This is an application policy: TypeScript has no checked exceptions and does not require callers
to consume a `Result`. Handle every returned result and await or explicitly handle every promise.
Promise lint rules do not establish that the fulfilled result's error branch was handled.

## 8. Small modern habits

- Use `const` type parameters when a generic helper needs literal inference, with readonly
  constraints for readonly inputs. They cannot recover literal information already widened away.
- Use `NoInfer<T>` on dependent arguments when another argument must control inference.
- Prefer inferred predicates for ordinary narrowing, such as `.filter(value => value !== undefined)`.
  Handwritten `value is T` and `asserts value is T` declarations are trusted claims, not verified
  proofs; test their implementation. See
  [inferred type predicates](https://www.typescriptlang.org/docs/handbook/release-notes/typescript-5-5.html#inferred-type-predicates).
- Use `readonly [T, ...T[]]` when a collection must be nonempty. Validate that invariant at entry.
  Template literal types can express string structure; semantic constraints still need validation.
- Keep every owned level of parsed data readonly, including nested arrays, maps, and sets. Both
  `Readonly<T>` and Zod's `.readonly()` are shallow; apply readonly schemas to nested containers too.
  Zod also shallowly freezes the wrapped output. Freezing a `Map` or `Set` object does not disable
  its mutating methods. Mutate local builders, and avoid exposing mutable aliases to parsed data.
- Declare return contracts on exported domain operations, and infer local values and schema shapes.
  Describe callbacks with function-valued properties to avoid method parameter bivariance.
- Use `using` / `await using` for disposable resources on Node 24. Verify the particular API's
  minimum patch version and disposal behavior: for example,
  [`mkdtempDisposable`](https://nodejs.org/docs/latest-v24.x/api/fs.html#fspromisesmkdtempdisposableprefix-options)
  requires Node 24.4. Await asynchronous cleanup and verify subprocess termination separately from
  merely requesting it.

## 9. Test the guarantees

Include compile-time fixtures in a configuration checked by CI. Use passing examples and targeted
`@ts-expect-error` cases with descriptions for critical contracts: rejected raw or incompatible
identifiers, missing handlers, forbidden payload combinations, and attempted mutation. Ensure each
negative case fails for the intended reason. Markdown examples do not run as tests.

Pair type checks with runtime tests for parser rejection, transformations, domain error mapping,
and generated contract compatibility. Test custom predicates and the invariants behind any trusted
assertion.

## Not used

- Decorators in sources executed directly by Node 24; type stripping does not transform them.
- Unchecked assertions, double assertions, non-null `!`, and `any` in domain code. `as const` is
  allowed; the narrow, tested constructor exception for custom brands is described above.
- Hand-written types or interfaces duplicating schemas, and generic `parse<T>` or `fetch<T>` APIs
  that claim a caller-selected type without validating it.
- Custom "enum helper" factories; the patterns above need no abstraction.
