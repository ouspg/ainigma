import { createHash } from "node:crypto";
import { parse as parseToml } from "smol-toml";
import { z } from "zod";
import type { Database } from "@ainigma/supabase-types/private";

import { categoryKeySchema, taskKeySchema, taskVersionSchema } from "../domain/bootstrap-task.ts";
import { trackKeySchema } from "../domain/identifiers.ts";
import { err, ok, type Result } from "../domain/result.ts";

type TaskEnums = Database["private"]["Enums"];
// New backends require an explicit publisher support declaration.
const taskBackends = {
  static: "static",
  artifact: "artifact",
  instance: "instance",
} satisfies { [Backend in TaskEnums["task_backend"]]: Backend };

const stageKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);
const capabilitySchema = z.string().regex(/^[a-z][a-z0-9:_-]{0,63}$/);
const labelKeySchema = z.string().regex(/^[a-z][a-z0-9_.:-]{0,63}$/);
const hasControl = (value: string): boolean => /\p{Cc}/u.test(value);
const utf8Bytes = (value: string): number => Buffer.byteLength(value, "utf8");
const labelValueSchema = z
  .string()
  .min(1)
  .max(128)
  .refine((value) => value.trim() === value);
const nameSchema = z
  .string()
  .min(1)
  .max(255)
  .refine((value) => value.trim() === value && !hasControl(value) && utf8Bytes(value) <= 255);
const downloadNameSchema = nameSchema.refine(
  (value) => value !== "." && value !== ".." && !value.includes("/") && !value.includes("\\"),
);
const mediaTypeSchema = z
  .string()
  .min(3)
  .max(255)
  .regex(/^[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*\/[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*$/);
const parameterKeySchema = z.string().regex(/^[A-Z][A-Z0-9_]{0,63}$/);
const parameterValueSchema = z
  .string()
  .max(512)
  .refine((value) => !hasControl(value) && utf8Bytes(value) <= 512);
const relativePathSchema = z
  .string()
  .min(1)
  .max(1_024)
  .refine(
    (value) =>
      !value.includes("\\") &&
      !hasControl(value) &&
      utf8Bytes(value) <= 1_024 &&
      value.split("/").every((part) => part !== "" && part !== "." && part !== ".."),
  );
const outputKindSchema = z.union([
  z.strictObject({ resource: relativePathSchema }),
  z.strictObject({ instance: relativePathSchema }),
  z.strictObject({ readme: relativePathSchema }),
  z.strictObject({ meta: relativePathSchema }),
  z.strictObject({ internal: relativePathSchema }),
]);
const outputSchema = z.strictObject({
  kind: outputKindSchema,
  key: stageKeySchema.optional(),
  name: downloadNameSchema.optional(),
  media_type: mediaTypeSchema.optional(),
});
const buildSchema = z.strictObject({
  directory: relativePathSchema,
  builder: z.strictObject({ shell: z.strictObject({ entrypoint: relativePathSchema.optional() }) }),
  parameters: z.record(parameterKeySchema, parameterValueSchema).optional(),
  output: z.array(outputSchema).max(64).optional(),
});
// TOML distinguishes integer literals from whole-valued floats. Preserve that
// distinction until validation so the builder accepts the published contract.
const tomlInteger = z.bigint().transform(Number);
const stageFields = {
  id: stageKeySchema,
  weight: tomlInteger.pipe(z.int().min(1).max(1_000_000)).default(1),
  required: z.boolean().default(true),
};
const stageSchema = z.union([
  z.strictObject({ ...stageFields, flag: z.strictObject({ kind: z.literal("pure_random") }) }),
  z.strictObject({
    ...stageFields,
    answer: z.strictObject({ kind: z.literal("builder") }),
    allow_generated_answer_reuse: z.boolean().default(false),
  }),
]);
const serviceSchema = z.strictObject({
  port: tomlInteger.pipe(z.int().min(1).max(65535)),
  readiness: z
    .discriminatedUnion("type", [
      z.strictObject({ type: z.literal("tcp") }),
      z.strictObject({ type: z.literal("ssh") }),
      z.strictObject({
        type: z.literal("http"),
        path: z
          .string()
          .max(256)
          .regex(/^\/(?:[A-Za-z0-9._~-]+\/)*[A-Za-z0-9._~-]*$/)
          .refine((path) => path.split("/").every((part) => part !== "." && part !== "..")),
        status: tomlInteger.pipe(z.int().min(200).max(299)).default(200),
      }),
    ])
    .default({ type: "tcp" }),
});
const sandboxLimitsSchema = z
  .strictObject({
    cpus: tomlInteger.pipe(z.int().min(1).max(16)).optional(),
    memory_mib: tomlInteger.pipe(z.int().min(64).max(65_536)).optional(),
  })
  .refine((limits) => limits.cpus !== undefined || limits.memory_mib !== undefined);
const taskSchema = z.strictObject({
  id: taskKeySchema,
  name: nameSchema,
  version: taskVersionSchema.optional(),
  backend: z.enum(taskBackends),
  service: serviceSchema.optional(),
  sandbox_limits: sandboxLimitsSchema.optional(),
  points: z.union([tomlInteger.pipe(z.int().nonnegative()), z.string()]),
  required_capabilities: z.array(capabilitySchema).max(32).default([]),
  required_labels: z
    .record(labelKeySchema, labelValueSchema)
    .refine((value) => Object.keys(value).length <= 64)
    .default({}),
  stages: z.array(stageSchema).max(64).default([]),
  build: buildSchema.optional(),
});
const contractSchema = z.strictObject({
  schema_version: tomlInteger.pipe(z.literal(3)),
  track_key: trackKeySchema,
  name: nameSchema,
  version: taskVersionSchema,
  categories: z
    .array(
      z.strictObject({
        number: tomlInteger.pipe(z.int().positive().max(4_294_967_295)),
        name: nameSchema,
        category_key: categoryKeySchema,
        tasks: z.array(taskSchema).min(1),
      }),
    )
    .min(1)
    .max(256),
});

export interface PublishedTask {
  readonly task_key: string;
  readonly task_version: string;
  readonly backend: TaskEnums["task_backend"];
  readonly service?: z.infer<typeof serviceSchema>;
  readonly sandbox_limits?: z.infer<typeof sandboxLimitsSchema>;
  readonly category_key: string;
  readonly points: Readonly<{ numerator: number; denominator: number }>;
  readonly required_capabilities: readonly string[];
  readonly required_labels: Readonly<Record<string, string>>;
  readonly content_digest: string;
  readonly stages: readonly Readonly<{
    stage_key: string;
    stage_type: TaskEnums["task_stage_type"] & "generated_answer";
    weight: number;
    is_required: boolean;
    scoring_mode: TaskEnums["task_scoring_mode"] & "automatic";
    normalizer: TaskEnums["task_normalizer"] & "exact-v1";
    verifier_kind: TaskEnums["task_verifier_kind"] & "generated";
    max_answer_bytes: number;
    allow_generated_answer_reuse: boolean;
  }>[];
}

export interface ParsedTaskContract {
  readonly trackKey: string;
  readonly tasks: readonly PublishedTask[];
}

export type TaskContractFailure = Readonly<{ message: string }>;

function gcd(left: number, right: number): number {
  while (right !== 0) [left, right] = [right, left % right];
  return left;
}

function pointsFraction(
  value: number | string,
): Result<PublishedTask["points"], TaskContractFailure> {
  const parts =
    typeof value === "number"
      ? [value, 1]
      : value
          .match(/^(0|[1-9][0-9]*)\/([1-9][0-9]*)$/)
          ?.slice(1)
          .map(Number);
  if (!parts || parts.length !== 2)
    return err({ message: `Invalid points value ${JSON.stringify(value)}.` });
  const [numerator, denominator] = parts;
  if (
    numerator === undefined ||
    denominator === undefined ||
    !Number.isSafeInteger(numerator) ||
    !Number.isSafeInteger(denominator) ||
    numerator > 1_000_000_000 ||
    denominator < 1 ||
    denominator > 1_000_000_000 ||
    gcd(numerator, denominator) !== 1
  ) {
    return err({
      message: `Points must be a reduced fraction within database limits: ${JSON.stringify(value)}.`,
    });
  }
  return ok({ numerator, denominator });
}

function stableJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(stableJson).join(",")}]`;
  if (value !== null && typeof value === "object") {
    const object = value as Record<string, unknown>;
    return `{${Object.keys(object)
      .filter((key) => object[key] !== undefined)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${stableJson(object[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value) ?? "null";
}

export function parseTaskContract(source: string): Result<ParsedTaskContract, TaskContractFailure> {
  let input: unknown;
  try {
    input = parseToml(source, { integersAsBigInt: true });
  } catch (error) {
    return err({
      message: `Invalid task contract TOML: ${error instanceof Error ? error.message : "parse failed"}`,
    });
  }
  const parsed = contractSchema.safeParse(input);
  if (!parsed.success) {
    return err({
      message: `Invalid task contract: ${parsed.error.issues[0]?.path.join(".")}: ${parsed.error.issues[0]?.message}`,
    });
  }
  const seenCategories = new Set<number>();
  const seenTasks = new Set<string>();
  const tasks: PublishedTask[] = [];
  for (const category of parsed.data.categories) {
    if (seenCategories.has(category.number))
      return err({ message: `Duplicate category number ${category.number}.` });
    seenCategories.add(category.number);
    for (const task of category.tasks) {
      if (tasks.length >= 256) return err({ message: "A contract may publish at most 256 tasks." });
      if (seenTasks.has(task.id)) return err({ message: `Duplicate task ${task.id}.` });
      seenTasks.add(task.id);
      const points = pointsFraction(task.points);
      if (!points.ok) return err({ message: `${task.id}: ${points.error.message}` });
      if (task.sandbox_limits && task.backend !== "instance") {
        return err({ message: `${task.id}: only instance tasks can declare sandbox limits.` });
      }
      if (task.service && task.backend !== "instance") {
        return err({ message: `${task.id}: only instance tasks can declare a service.` });
      }
      if (task.backend === "static") {
        if (task.build || task.stages.length !== 0 || points.value.numerator !== 0) {
          return err({
            message: `${task.id}: static tasks must have zero points and no build or generated stages.`,
          });
        }
      } else if (!task.build) {
        return err({ message: `${task.id}: built tasks require a build definition.` });
      }
      if (points.value.numerator > 0 && task.stages.length === 0) {
        return err({
          message: `${task.id}: a scored task requires a generated answer stage.`,
        });
      }
      const stageKeys = task.stages.map((stage) => stage.id);
      if (new Set(stageKeys).size !== stageKeys.length)
        return err({ message: `${task.id}: duplicate stage id.` });
      if (points.value.numerator > 0 && !task.stages.some((stage) => stage.required)) {
        return err({
          message: `${task.id}: a scored task requires a required answer stage.`,
        });
      }
      if (new Set(task.required_capabilities).size !== task.required_capabilities.length) {
        return err({ message: `${task.id}: duplicate worker capability.` });
      }
      const outputs = task.build?.output ?? [];
      const instanceCount = outputs.filter((output) => "instance" in output.kind).length;
      const resourceCount = outputs.filter((output) => "resource" in output.kind).length;
      if (resourceCount > 16)
        return err({ message: `${task.id}: too many downloadable resources.` });
      const outputPaths = outputs.map((output) => Object.values(output.kind)[0]);
      if (new Set(outputPaths).size !== outputPaths.length)
        return err({ message: `${task.id}: duplicate output path.` });
      const outputKeys = outputs.flatMap(({ key }) => (key === undefined ? [] : [key]));
      if (new Set(outputKeys).size !== outputKeys.length)
        return err({ message: `${task.id}: duplicate output key.` });
      const downloadNames = outputs.flatMap((output) =>
        "resource" in output.kind
          ? [output.name ?? output.kind.resource.slice(output.kind.resource.lastIndexOf("/") + 1)]
          : [],
      );
      if (downloadNames.some((name) => !downloadNameSchema.safeParse(name).success)) {
        return err({ message: `${task.id}: invalid download name.` });
      }
      if (new Set(downloadNames).size !== downloadNames.length)
        return err({ message: `${task.id}: duplicate download name.` });
      for (const output of outputs) {
        const keyed = "resource" in output.kind || "readme" in output.kind || "meta" in output.kind;
        if (keyed !== (output.key !== undefined))
          return err({ message: `${task.id}: output key does not match its kind.` });
        if (
          !("resource" in output.kind) &&
          (output.name !== undefined || output.media_type !== undefined)
        ) {
          return err({ message: `${task.id}: only a resource may set download metadata.` });
        }
      }
      if (
        (task.backend === "instance" && instanceCount !== 1) ||
        (task.backend === "artifact" && (instanceCount !== 0 || resourceCount === 0))
      ) {
        return err({
          message: `${task.id}: build outputs do not match ${task.backend} backend.`,
        });
      }
      tasks.push({
        task_key: task.id,
        task_version: task.version ?? parsed.data.version,
        backend: task.backend,
        ...(task.service && { service: task.service }),
        ...(task.sandbox_limits && { sandbox_limits: task.sandbox_limits }),
        category_key: category.category_key,
        points: points.value,
        required_capabilities: task.required_capabilities,
        required_labels: task.required_labels,
        // The hashed key stays `assignment`: published digests predate the
        // task rename, and changing it would version every task again.
        content_digest: createHash("sha256")
          .update(stableJson({ category: category.category_key, assignment: task }))
          .digest("hex"),
        stages: task.stages.map((stage) => ({
          stage_key: stage.id,
          stage_type: "generated_answer",
          weight: stage.weight,
          is_required: stage.required,
          scoring_mode: "automatic",
          normalizer: "exact-v1",
          verifier_kind: "generated",
          max_answer_bytes: 128,
          allow_generated_answer_reuse:
            "answer" in stage ? stage.allow_generated_answer_reuse : false,
        })),
      });
    }
  }
  return ok({ trackKey: parsed.data.track_key, tasks });
}
