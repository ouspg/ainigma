import { isIPv4 } from "node:net";
import { join } from "node:path";
import type { DeploymentEnvironment } from "./deployment.ts";

export const workerProfiles = {
  github: {
    capability: "ainigma_external_provisioning_worker",
    environmentVariable: "DATABASE_URL",
    host: "data",
  },
  vm_worker: {
    capability: "ainigma_vm_worker",
    environmentVariable: "AINIGMA_VM_WORKER_DATABASE_URL",
    host: "worker",
  },
  artifact_builder: {
    capability: "ainigma_artifact_builder",
    environmentVariable: "DATABASE_URL",
    host: "worker",
  },
} as const;

export type WorkerProfile = keyof typeof workerProfiles;
export type WorkerEnvironment = DeploymentEnvironment;
export interface WorkerDefinition {
  readonly name: string;
  readonly profile: WorkerProfile;
  readonly passwordVersion: number;
}
export interface WorkerCredential extends WorkerDefinition {
  readonly password: string;
}
export interface WorkerSecretBundle {
  readonly environment: WorkerEnvironment;
  readonly databasePrivateIpv4: string;
  readonly credentials: readonly WorkerCredential[];
}

const validLogin = /^ainigma_[a-z][a-z0-9_]{0,54}$/;
const isProfile = (value: unknown): value is WorkerProfile =>
  typeof value === "string" && Object.hasOwn(workerProfiles, value);

export function workerEnvironment(value: string): WorkerEnvironment {
  if (value === "staging" || value === "production") return value;
  throw new Error("Worker-login stack must be staging or production");
}

export function configuredWorkers(value: unknown): WorkerDefinition[] {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new Error("workers must map login names to worker definitions");
  return Object.entries(value).map(([name, definition]) => {
    if (!validLogin.test(name) || !definition || typeof definition !== "object")
      throw new Error(
        "Workers require valid ainigma_ login names and definitions",
      );
    const { profile, passwordVersion = 1 } = definition as Record<
      string,
      unknown
    >;
    if (!isProfile(profile))
      throw new Error("Workers require an approved profile");
    if (
      !Number.isSafeInteger(passwordVersion) ||
      (passwordVersion as number) < 1
    )
      throw new Error("passwordVersion must be a positive integer");
    return { name, profile, passwordVersion: passwordVersion as number };
  });
}

export function validateCredentials(value: unknown): WorkerSecretBundle {
  if (!value || typeof value !== "object")
    throw new Error("Missing workerSecrets output");
  const bundle = value as Partial<WorkerSecretBundle>;
  const environment = workerEnvironment(String(bundle.environment));
  if (
    !isIPv4(String(bundle.databasePrivateIpv4)) ||
    !Array.isArray(bundle.credentials)
  )
    throw new Error("Invalid workerSecrets output");
  const credentials = bundle.credentials.map((credential) => {
    if (!credential || typeof credential !== "object")
      throw new Error("Invalid worker credential");
    const candidate = credential as Partial<WorkerCredential>;
    const [definition] = configuredWorkers({
      [String(candidate.name)]: {
        profile: candidate.profile,
        passwordVersion: candidate.passwordVersion,
      },
    });
    if (
      !definition ||
      typeof candidate.password !== "string" ||
      candidate.password.length < 32
    )
      throw new Error("Invalid worker credential");
    return { ...definition, password: candidate.password };
  });
  return {
    environment,
    databasePrivateIpv4: String(bundle.databasePrivateIpv4),
    credentials,
  };
}

export function workerSecretPath(
  root: string,
  environment: WorkerEnvironment,
  worker: WorkerDefinition,
) {
  return join(
    root,
    "infra/nix/secrets/workers",
    environment,
    workerProfiles[worker.profile].host,
    `${worker.name}.yaml`,
  );
}

export function workerDatabaseUrl(
  worker: WorkerCredential,
  databasePrivateIpv4: string,
  tenantId: string,
  database: string,
) {
  if (!isIPv4(databasePrivateIpv4))
    throw new Error("Invalid database private IPv4 address");
  if (!/^[a-zA-Z0-9_-]+$/.test(tenantId))
    throw new Error("Invalid Supavisor tenant ID");
  if (!/^[a-zA-Z_][a-zA-Z0-9_-]*$/.test(database))
    throw new Error("Invalid database name");
  const url = new URL("postgresql://placeholder/postgres");
  url.username = `${worker.name}.${tenantId}`;
  url.password = worker.password;
  url.hostname =
    workerProfiles[worker.profile].host === "data"
      ? "127.0.0.1"
      : databasePrivateIpv4;
  url.port = "5432";
  url.pathname = `/${database}`;
  url.searchParams.set("sslmode", "disable");
  return url.toString();
}
