import { createHash } from "node:crypto";
import { parse as parseToml } from "smol-toml";
import { z } from "zod";
import type { Database } from "@ainigma/supabase-types/private";

import {
  assignmentGroupKeySchema,
  assignmentKeySchema,
  assignmentVersionSchema,
} from "../domain/bootstrap-assignment.ts";
import { courseDefinitionKeySchema } from "../domain/course-identifiers.ts";
import { err, ok, type Result } from "../domain/result.ts";

type AssignmentEnums = Database["private"]["Enums"];
// New backends require an explicit publisher support declaration.
const assignmentBackends = {
  static: "static",
  artifact: "artifact",
  instance: "instance",
} satisfies { [Backend in AssignmentEnums["assignment_backend"]]: Backend };

const subpartKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);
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
  key: subpartKeySchema.optional(),
  name: downloadNameSchema.optional(),
  media_type: mediaTypeSchema.optional(),
});
const buildSchema = z.strictObject({
  directory: relativePathSchema,
  builder: z.strictObject({ shell: z.strictObject({ entrypoint: relativePathSchema.optional() }) }),
  parameters: z.record(parameterKeySchema, parameterValueSchema).optional(),
  output: z.array(outputSchema).max(64).optional(),
});
const stageFields = {
  id: subpartKeySchema,
  weight: z.number().int().min(1).max(1_000_000).default(1),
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
const assignmentSchema = z.strictObject({
  id: assignmentKeySchema,
  name: nameSchema,
  version: assignmentVersionSchema.optional(),
  backend: z.enum(assignmentBackends),
  points: z.union([z.number().int().safe().nonnegative(), z.string()]),
  required_capabilities: z.array(capabilitySchema).max(32).default([]),
  required_labels: z
    .record(labelKeySchema, labelValueSchema)
    .refine((value) => Object.keys(value).length <= 64)
    .default({}),
  stages: z.array(stageSchema).max(64).default([]),
  build: buildSchema.optional(),
});
const contractSchema = z.strictObject({
  schema_version: z.literal(2),
  course_definition_key: courseDefinitionKeySchema,
  name: nameSchema,
  version: assignmentVersionSchema,
  categories: z
    .array(
      z.strictObject({
        number: z.number().int().positive().max(4_294_967_295),
        name: nameSchema,
        group_key: assignmentGroupKeySchema,
        assignments: z.array(assignmentSchema).min(1),
      }),
    )
    .min(1)
    .max(256),
});

export interface PublishedAssignment {
  readonly assignment_key: string;
  readonly assignment_version: string;
  readonly backend: AssignmentEnums["assignment_backend"];
  readonly group_key: string;
  readonly points: Readonly<{ numerator: number; denominator: number }>;
  readonly required_capabilities: readonly string[];
  readonly required_labels: Readonly<Record<string, string>>;
  readonly content_digest: string;
  readonly subparts: readonly Readonly<{
    subpart_key: string;
    subpart_type: AssignmentEnums["assignment_subpart_type"] & "generated_answer";
    weight: number;
    is_required: boolean;
    scoring_mode: AssignmentEnums["assignment_scoring_mode"] & "automatic";
    normalizer: AssignmentEnums["assignment_normalizer"] & "exact-v1";
    verifier_kind: AssignmentEnums["assignment_verifier_kind"] & "generated";
    max_answer_bytes: number;
    allow_generated_answer_reuse: boolean;
  }>[];
}

export interface ParsedAssignmentContract {
  readonly courseDefinitionKey: string;
  readonly assignments: readonly PublishedAssignment[];
}

export type AssignmentContractFailure = Readonly<{ message: string }>;

function gcd(left: number, right: number): number {
  while (right !== 0) [left, right] = [right, left % right];
  return left;
}

function pointsFraction(
  value: number | string,
): Result<PublishedAssignment["points"], AssignmentContractFailure> {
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

export function parseAssignmentContract(
  source: string,
): Result<ParsedAssignmentContract, AssignmentContractFailure> {
  let input: unknown;
  try {
    input = parseToml(source);
  } catch (error) {
    return err({
      message: `Invalid assignment contract TOML: ${error instanceof Error ? error.message : "parse failed"}`,
    });
  }
  const parsed = contractSchema.safeParse(input);
  if (!parsed.success) {
    return err({
      message: `Invalid assignment contract: ${parsed.error.issues[0]?.path.join(".")}: ${parsed.error.issues[0]?.message}`,
    });
  }
  const seenCategories = new Set<number>();
  const seenAssignments = new Set<string>();
  const assignments: PublishedAssignment[] = [];
  for (const category of parsed.data.categories) {
    if (seenCategories.has(category.number))
      return err({ message: `Duplicate category number ${category.number}.` });
    seenCategories.add(category.number);
    for (const assignment of category.assignments) {
      if (assignments.length >= 256)
        return err({ message: "A contract may publish at most 256 assignments." });
      if (seenAssignments.has(assignment.id))
        return err({ message: `Duplicate assignment ${assignment.id}.` });
      seenAssignments.add(assignment.id);
      const points = pointsFraction(assignment.points);
      if (!points.ok) return err({ message: `${assignment.id}: ${points.error.message}` });
      if (assignment.backend === "static") {
        if (assignment.build || assignment.stages.length !== 0 || points.value.numerator !== 0) {
          return err({
            message: `${assignment.id}: static assignments must have zero points and no build or generated stages.`,
          });
        }
      } else if (!assignment.build) {
        return err({ message: `${assignment.id}: built assignments require a build definition.` });
      }
      if (points.value.numerator > 0 && assignment.stages.length === 0) {
        return err({
          message: `${assignment.id}: a scored assignment requires a generated answer stage.`,
        });
      }
      const stageKeys = assignment.stages.map((stage) => stage.id);
      if (new Set(stageKeys).size !== stageKeys.length)
        return err({ message: `${assignment.id}: duplicate stage id.` });
      if (points.value.numerator > 0 && !assignment.stages.some((stage) => stage.required)) {
        return err({
          message: `${assignment.id}: a scored assignment requires a required answer stage.`,
        });
      }
      if (
        new Set(assignment.required_capabilities).size !== assignment.required_capabilities.length
      ) {
        return err({ message: `${assignment.id}: duplicate worker capability.` });
      }
      const outputs = assignment.build?.output ?? [];
      const instanceCount = outputs.filter((output) => "instance" in output.kind).length;
      const resourceCount = outputs.filter((output) => "resource" in output.kind).length;
      if (resourceCount > 16)
        return err({ message: `${assignment.id}: too many downloadable resources.` });
      const outputPaths = outputs.map((output) => Object.values(output.kind)[0]);
      if (new Set(outputPaths).size !== outputPaths.length)
        return err({ message: `${assignment.id}: duplicate output path.` });
      const outputKeys = outputs.flatMap(({ key }) => (key === undefined ? [] : [key]));
      if (new Set(outputKeys).size !== outputKeys.length)
        return err({ message: `${assignment.id}: duplicate output key.` });
      const downloadNames = outputs.flatMap((output) =>
        "resource" in output.kind
          ? [output.name ?? output.kind.resource.slice(output.kind.resource.lastIndexOf("/") + 1)]
          : [],
      );
      if (downloadNames.some((name) => !downloadNameSchema.safeParse(name).success)) {
        return err({ message: `${assignment.id}: invalid download name.` });
      }
      if (new Set(downloadNames).size !== downloadNames.length)
        return err({ message: `${assignment.id}: duplicate download name.` });
      for (const output of outputs) {
        const keyed = "resource" in output.kind || "readme" in output.kind || "meta" in output.kind;
        if (keyed !== (output.key !== undefined))
          return err({ message: `${assignment.id}: output key does not match its kind.` });
        if (
          !("resource" in output.kind) &&
          (output.name !== undefined || output.media_type !== undefined)
        ) {
          return err({ message: `${assignment.id}: only a resource may set download metadata.` });
        }
      }
      if (
        (assignment.backend === "instance" && instanceCount !== 1) ||
        (assignment.backend === "artifact" && (instanceCount !== 0 || resourceCount === 0))
      ) {
        return err({
          message: `${assignment.id}: build outputs do not match ${assignment.backend} backend.`,
        });
      }
      assignments.push({
        assignment_key: assignment.id,
        assignment_version: assignment.version ?? parsed.data.version,
        backend: assignment.backend,
        group_key: category.group_key,
        points: points.value,
        required_capabilities: assignment.required_capabilities,
        required_labels: assignment.required_labels,
        content_digest: createHash("sha256")
          .update(stableJson({ category: category.group_key, assignment }))
          .digest("hex"),
        subparts: assignment.stages.map((stage) => ({
          subpart_key: stage.id,
          subpart_type: "generated_answer",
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
  return ok({ courseDefinitionKey: parsed.data.course_definition_key, assignments });
}
