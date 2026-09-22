import { isIPv4 } from "node:net";
import { join } from "node:path";
import { deploymentStack, type DeploymentEnvironment } from "./deployment.ts";
import {
  isPositiveInteger,
  isPostgresDatabase,
  isRecord,
  isSupavisorTenant,
  isWorkerLogin,
} from "./validation.ts";

export const workerProfiles = {
  github: {
    capability: "ainigma_external_provisioning_worker",
    delivery: "host",
    environmentVariable: "DATABASE_URL",
    host: "data",
  },
  instance_worker: {
    capability: "ainigma_instance_worker",
    delivery: "host",
    environmentVariable: "AINIGMA_SANDBOX_WORKER_DATABASE_URL",
    host: "worker",
  },
  ingress: {
    capability: "ainigma_ingress",
    delivery: "host",
    environmentVariable: "AINIGMA_INGRESS_DATABASE_URL",
    host: "worker",
  },
  artifact_builder: {
    capability: "ainigma_artifact_builder",
    delivery: "host",
    environmentVariable: "DATABASE_URL",
    host: "worker",
  },
  publisher: {
    capability: "ainigma_publisher",
    delivery: "operator",
    environmentVariable: "AINIGMA_DATABASE_URL",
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

export interface PublisherDatabaseEndpoint {
  readonly host: string;
  readonly port: number;
  readonly database: string;
  readonly sslmode: "disable" | "verify-full";
  readonly sslrootcert?: string;
}

const isProfile = (value: unknown): value is WorkerProfile =>
  typeof value === "string" && Object.hasOwn(workerProfiles, value);

export const workerEnvironment = deploymentStack;

function configuredWorker(name: string, value: unknown): WorkerDefinition {
  if (!isWorkerLogin(name) || !isRecord(value))
    throw new Error("Workers require valid ainigma_ login names and definitions");
  const { profile, passwordVersion = 1 } = value;
  if (!isProfile(profile)) throw new Error("Workers require an approved profile");
  if (!isPositiveInteger(passwordVersion))
    throw new Error("passwordVersion must be a positive integer");
  return { name, profile, passwordVersion };
}

export function configuredWorkers(value: unknown): WorkerDefinition[] {
  if (!isRecord(value)) throw new Error("workers must map login names to worker definitions");
  return Object.entries(value).map(([name, definition]) => configuredWorker(name, definition));
}

export function validateCredentials(value: unknown): WorkerSecretBundle {
  if (!isRecord(value)) throw new Error("Missing workerSecrets output");
  const environment = workerEnvironment(String(value["environment"]));
  const databasePrivateIpv4 = value["databasePrivateIpv4"];
  const rawCredentials = value["credentials"];
  if (
    typeof databasePrivateIpv4 !== "string" ||
    !isIPv4(databasePrivateIpv4) ||
    !Array.isArray(rawCredentials)
  )
    throw new Error("Invalid workerSecrets output");
  const credentials = rawCredentials.map((credential) => {
    if (!isRecord(credential)) throw new Error("Invalid worker credential");
    const definition = configuredWorker(String(credential["name"]), credential);
    const password = credential["password"];
    if (typeof password !== "string" || password.length < 32)
      throw new Error("Invalid worker credential");
    return { ...definition, password };
  });
  return {
    environment,
    databasePrivateIpv4,
    credentials,
  };
}

export function workerSecretPath(
  root: string,
  environment: WorkerEnvironment,
  worker: WorkerDefinition,
) {
  const profile = workerProfiles[worker.profile];
  if (profile.delivery !== "host") {
    throw new Error("Operator credentials are not deployed to worker hosts");
  }
  return join(root, "infra/nix/secrets/workers", environment, profile.host, `${worker.name}.yaml`);
}

export function workerDatabaseUrl(
  worker: WorkerCredential,
  databasePrivateIpv4: string,
  tenantId: string,
  database: string,
) {
  if (!isIPv4(databasePrivateIpv4)) throw new Error("Invalid database private IPv4 address");
  if (!isSupavisorTenant(tenantId)) throw new Error("Invalid Supavisor tenant ID");
  if (!isPostgresDatabase(database)) throw new Error("Invalid database name");
  const profile = workerProfiles[worker.profile];
  if (profile.delivery !== "host") {
    throw new Error("Operator credentials do not use the worker session-pooler URL");
  }
  const url = new URL("postgresql://placeholder/postgres");
  url.username = `${worker.name}.${tenantId}`;
  url.password = worker.password;
  url.hostname = profile.host === "data" ? "127.0.0.1" : databasePrivateIpv4;
  url.port = "5432";
  url.pathname = `/${database}`;
  url.searchParams.set("sslmode", "disable");
  return url.toString();
}

/** Build the operator-only URL used through the reviewed DB tunnel. */
export function publisherDatabaseUrl(
  credential: WorkerCredential,
  endpoint: PublisherDatabaseEndpoint,
) {
  if (credential.profile !== "publisher") {
    throw new Error("Publisher URL requires a publisher credential");
  }
  if (
    endpoint.host.length === 0 ||
    !Number.isSafeInteger(endpoint.port) ||
    endpoint.port < 1 ||
    endpoint.port > 65_535 ||
    !isPostgresDatabase(endpoint.database)
  ) {
    throw new Error("Invalid publisher database endpoint");
  }
  if (
    endpoint.sslmode === "disable" &&
    !["localhost", "127.0.0.1", "::1"].includes(endpoint.host)
  ) {
    throw new Error("Plaintext publisher connections require a loopback tunnel");
  }
  if (endpoint.sslmode === "disable" && endpoint.sslrootcert !== undefined) {
    throw new Error("A CA certificate cannot be used when TLS is disabled");
  }
  const url = new URL("postgresql://placeholder/postgres");
  url.username = credential.name;
  url.password = credential.password;
  url.hostname = endpoint.host;
  url.port = String(endpoint.port);
  url.pathname = `/${endpoint.database}`;
  url.searchParams.set("sslmode", endpoint.sslmode);
  if (endpoint.sslrootcert !== undefined) {
    url.searchParams.set("sslrootcert", endpoint.sslrootcert);
  }
  return url.toString();
}
