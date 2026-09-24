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
const socketPath = /^\/[\x20-\x7e]{1,254}$/;

export interface ChallengeRegistration {
  readonly ingress: {
    readonly hostId: string;
    readonly login: string;
    readonly label: string;
    readonly uid: number;
  };
  readonly workers: readonly {
    readonly hostId: string;
    readonly login: string;
    readonly label: string;
    readonly courseId: string;
    readonly endpointId: string;
    readonly endpointGeneration: string;
    readonly enabled: boolean;
    readonly socketPath: string;
    readonly uid: number;
    readonly support: readonly WorkerAssignmentSupport[];
  }[];
}

function boundedUid(value: unknown): value is number {
  return Number.isSafeInteger(value) && Number(value) >= 0 && Number(value) <= 4_294_967_295;
}

function label(value: unknown): value is string {
  return (
    typeof value === "string" && value === value.trim() && value.length >= 1 && value.length <= 128
  );
}

function requiredString(record: Record<string, unknown>, key: string): string {
  const value = record[key];
  if (typeof value !== "string") throw new Error(`challengeRouting.${key} must be a string`);
  return value;
}

export function configuredChallengeRegistration(
  value: unknown,
  workers: readonly WorkerDefinition[],
): ChallengeRegistration | null {
  if (value === undefined || value === null) return null;
  if (!isRecord(value) || !isRecord(value["ingress"])) {
    throw new Error("challengeRouting requires ingress and workers");
  }
  const ingressValue = value["ingress"];
  const ingress = {
    hostId: requiredString(ingressValue, "hostId"),
    login: requiredString(ingressValue, "login"),
    label: requiredString(ingressValue, "label"),
    uid: ingressValue["uid"],
  };
  if (
    !uuid.test(ingress.hostId) ||
    !isWorkerLogin(ingress.login) ||
    !label(ingress.label) ||
    !boundedUid(ingress.uid) ||
    !workers.some((worker) => worker.name === ingress.login && worker.profile === "ingress")
  ) {
    throw new Error("challengeRouting ingress identity is invalid or not a configured ingress");
  }
  if (!Array.isArray(value["workers"]) || value["workers"].length === 0) {
    throw new Error("challengeRouting requires at least one sandbox worker");
  }
  const routes = value["workers"].map((item) => {
    if (!isRecord(item)) throw new Error("challengeRouting worker must be an object");
    const enabled = item["enabled"];
    if (typeof enabled !== "boolean") {
      throw new Error("challengeRouting sandbox worker enabled state must be a boolean");
    }
    const route = {
      hostId: requiredString(item, "hostId"),
      login: requiredString(item, "login"),
      label: requiredString(item, "label"),
      courseId: requiredString(item, "courseId"),
      endpointId: requiredString(item, "endpointId"),
      endpointGeneration: requiredString(item, "endpointGeneration"),
      enabled,
      socketPath: requiredString(item, "socketPath"),
      uid: item["uid"],
      support: item["support"],
    };
    if (
      !uuid.test(route.hostId) ||
      !uuid.test(route.courseId) ||
      !uuid.test(route.endpointId) ||
      !uuid.test(route.endpointGeneration) ||
      !isWorkerLogin(route.login) ||
      !label(route.label) ||
      !socketPath.test(route.socketPath) ||
      !boundedUid(route.uid) ||
      !workers.some((worker) => worker.name === route.login && worker.profile === "instance_worker")
    ) {
      throw new Error("challengeRouting sandbox worker or local endpoint is invalid");
    }
    return {
      ...route,
      uid: Number(route.uid),
      support: configuredWorkerAssignmentSupport(route.support, "challengeRouting sandbox worker", [
        "instance",
      ]),
    };
  });
  if (
    new Set(routes.map((route) => route.hostId)).size !== routes.length ||
    new Set(routes.map((route) => route.endpointId)).size !== routes.length ||
    new Set(routes.map((route) => route.socketPath)).size !== routes.length ||
    new Set(routes.map((route) => route.uid)).size !== routes.length ||
    routes.some((route) => route.uid === ingress.uid) ||
    routes.some((route) => route.hostId === ingress.hostId)
  ) {
    throw new Error("challengeRouting host, endpoint, socket, and peer identities must be unique");
  }
  return {
    ingress: { ...ingress, uid: Number(ingress.uid) },
    workers: routes,
  };
}

export function challengeRegistrationSql(registration: ChallengeRegistration): string {
  const statements = [
    "begin;",
    `select private.register_ingress_host(${sqlLiteral(registration.ingress.hostId)}::uuid, ${sqlLiteral(registration.ingress.login)}::name, ${sqlLiteral(registration.ingress.label)}, ${registration.ingress.uid});`,
  ];
  for (const worker of registration.workers) {
    statements.push(
      `select private.register_worker_host(${sqlLiteral(worker.hostId)}::uuid, ${sqlLiteral(worker.login)}::name, 'instance_worker'::private.worker_kind, ${sqlLiteral(worker.label)}, ${sqlLiteral(worker.courseId)}::uuid);`,
      ...worker.support.map((support) =>
        registerWorkerAssignmentSupportSql(worker.hostId, support),
      ),
      `select private.register_worker_ingress_endpoint(${sqlLiteral(worker.endpointId)}::uuid, ${sqlLiteral(worker.hostId)}::uuid, ${sqlLiteral(worker.endpointGeneration)}::uuid, 'local_unix'::private.ingress_transport_kind, ${sqlLiteral(worker.socketPath)}, ${worker.uid}, null, null, null, false);`,
      `select private.set_worker_ingress_endpoint_enabled(${sqlLiteral(worker.endpointId)}::uuid, ${sqlLiteral(worker.endpointGeneration)}::uuid, ${worker.enabled});`,
      `select private.bind_ingress_worker_endpoint(${sqlLiteral(registration.ingress.hostId)}::uuid, ${sqlLiteral(worker.endpointId)}::uuid);`,
    );
  }
  statements.push("commit;");
  return `${statements.join("\n")}\n`;
}

export function createChallengeRegistration(
  registration: ChallengeRegistration | null,
  environment: Record<string, pulumi.Input<string>>,
  loginNames: readonly pulumi.Input<string>[],
) {
  if (!registration) return undefined;
  const command = "psql -X -q -w -v ON_ERROR_STOP=1";
  return new local.Command(
    "challenge-ingress-registration",
    {
      create: command,
      update: command,
      stdin: challengeRegistrationSql(registration),
      environment,
      // The maintenance functions reject unknown or incorrectly privileged
      // login roles, so registration must follow role creation and auditing.
      triggers: [...loginNames],
      addPreviousOutputInEnv: false,
      logging: local.Logging.None,
    },
    { protect: true, retainOnDelete: true },
  );
}
