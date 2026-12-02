import { isRecord } from "./validation.ts";
import type { Enums } from "@ainigma/supabase-types/private";

const capability = /^[a-z][a-z0-9:_-]{0,63}$/;
const labelKey = /^[a-z][a-z0-9_.:-]{0,63}$/;

export interface WorkerAssignmentSupport {
  readonly backend: Extract<
    Enums<{ schema: "private" }, "assignment_backend">,
    "instance" | "artifact"
  >;
  readonly capabilities: readonly string[];
  readonly labels: Readonly<Record<string, string>>;
}

export function configuredWorkerAssignmentSupport(
  value: unknown,
  worker: string,
  permittedBackends: readonly WorkerAssignmentSupport["backend"][],
): readonly WorkerAssignmentSupport[] {
  if (!Array.isArray(value) || value.length === 0 || value.length > 16) {
    throw new Error(`${worker} support must be a nonempty bounded list`);
  }
  const support = value.map((item): WorkerAssignmentSupport => {
    if (!isRecord(item) || !Array.isArray(item["capabilities"]) || !isRecord(item["labels"])) {
      throw new Error(`${worker} support must include capabilities and labels`);
    }
    const backend = item["backend"];
    const capabilities = item["capabilities"];
    const labels = item["labels"];
    if (
      (backend !== "instance" && backend !== "artifact") ||
      !permittedBackends.includes(backend) ||
      !capabilities.every((entry) => typeof entry === "string" && capability.test(entry)) ||
      new Set(capabilities).size !== capabilities.length ||
      Object.keys(labels).length > 64 ||
      Object.entries(labels).some(
        ([key, labelValue]) =>
          !labelKey.test(key) ||
          typeof labelValue !== "string" ||
          labelValue.length < 1 ||
          labelValue.length > 128 ||
          labelValue !== labelValue.trim(),
      )
    ) {
      throw new Error(`${worker} support is invalid`);
    }
    return {
      backend,
      capabilities: capabilities.map((entry) => String(entry)),
      labels: Object.fromEntries(
        Object.entries(labels).map(([key, entry]) => [key, String(entry)]),
      ),
    };
  });
  if (new Set(support.map((entry) => entry.backend)).size !== support.length) {
    throw new Error(`${worker} support entries must be unique`);
  }
  return support;
}

export function sqlLiteral(value: string): string {
  return `'${value.replaceAll("'", "''")}'`;
}

export function registerWorkerAssignmentSupportSql(
  hostId: string,
  support: WorkerAssignmentSupport,
): string {
  const capabilities = support.capabilities.map(sqlLiteral).join(", ");
  return `select private.register_worker_assignment_support(${sqlLiteral(hostId)}::uuid, ${sqlLiteral(support.backend)}::private.assignment_backend, array[${capabilities}]::private.assignment_capability[], ${sqlLiteral(JSON.stringify(support.labels))}::jsonb);`;
}
