import * as pulumi from "@pulumi/pulumi";
import { local } from "@pulumi/command";
import { isRecord, isWorkerLogin } from "./validation.ts";
import type { WorkerDefinition } from "./worker-secrets.ts";
import {
  configuredWorkerAssignmentSupport,
  registerWorkerAssignmentSupportSql,
  sqlLiteral,
  type WorkerAssignmentSupport,
} from "./worker-assignment-support.ts";

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export interface ArtifactBuilderRegistration {
  readonly hostId: string;
  readonly login: string;
  readonly label: string;
  readonly support: readonly WorkerAssignmentSupport[];
}

function requiredString(value: Record<string, unknown>, key: string): string {
  const result = value[key];
  if (typeof result !== "string") throw new Error(`artifactBuilder.${key} must be a string`);
  return result;
}

export function configuredArtifactBuilderRegistration(
  value: unknown,
  workers: readonly WorkerDefinition[],
): ArtifactBuilderRegistration | null {
  if (value === undefined || value === null) return null;
  if (!isRecord(value) || !Array.isArray(value["support"])) {
    throw new Error("artifactBuilder requires a host and support list");
  }
  const hostId = requiredString(value, "hostId");
  const login = requiredString(value, "login");
  const label = requiredString(value, "label");
  if (
    !uuid.test(hostId) ||
    !isWorkerLogin(login) ||
    label !== label.trim() ||
    label.length < 1 ||
    label.length > 128 ||
    !workers.some((worker) => worker.name === login && worker.profile === "artifact_builder")
  ) {
    throw new Error("artifactBuilder host identity is invalid or its login is not configured");
  }
  const support = configuredWorkerAssignmentSupport(value["support"], "artifactBuilder", [
    "instance",
    "artifact",
  ]);
  return { hostId, login, label, support };
}

export function artifactBuilderRegistrationSql(registration: ArtifactBuilderRegistration): string {
  const statements = [
    "begin;",
    `select private.register_worker_host(${sqlLiteral(registration.hostId)}::uuid, ${sqlLiteral(registration.login)}::name, 'artifact_builder'::private.worker_kind, ${sqlLiteral(registration.label)}, null);`,
  ];
  for (const support of registration.support) {
    statements.push(registerWorkerAssignmentSupportSql(registration.hostId, support));
  }
  statements.push("commit;");
  return `${statements.join("\n")}\n`;
}

export function createArtifactBuilderRegistration(
  registration: ArtifactBuilderRegistration | null,
  environment: Record<string, pulumi.Input<string>>,
  loginNames: readonly pulumi.Input<string>[],
) {
  if (!registration) return undefined;
  const command = "psql -X -q -w -v ON_ERROR_STOP=1";
  return new local.Command(
    "artifact-builder-registration",
    {
      create: command,
      update: command,
      stdin: artifactBuilderRegistrationSql(registration),
      environment,
      triggers: [...loginNames],
      addPreviousOutputInEnv: false,
      logging: local.Logging.None,
    },
    { protect: true, retainOnDelete: true },
  );
}
