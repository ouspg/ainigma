import { readFileSync } from "node:fs";
import * as pulumi from "@pulumi/pulumi";
import * as postgresql from "@pulumi/postgresql";
import * as random from "@pulumi/random";
import { local } from "@pulumi/command";
import {
  configuredWorkers,
  workerProfiles,
  type WorkerDefinition,
  type WorkerProfile,
} from "./worker-secrets.ts";
import { isWorkerLogin } from "./validation.ts";

export { configuredWorkers, type WorkerDefinition, type WorkerProfile };
export type DatabaseTransport =
  | { sslmode: "verify-full"; host: string; sslrootcert?: string }
  | {
      sslmode: "disable";
      host: "localhost" | "127.0.0.1" | "::1";
      sslrootcert?: never;
    };

export function databaseTransport(
  host: string,
  sslmode: unknown = "verify-full",
  sslrootcert?: string,
): DatabaseTransport {
  if (sslmode === "verify-full")
    return {
      host,
      sslmode,
      ...(sslrootcert === undefined ? {} : { sslrootcert }),
    };
  if (
    sslmode === "disable" &&
    sslrootcert === undefined &&
    (host === "localhost" || host === "127.0.0.1" || host === "::1")
  )
    return { host, sslmode };
  throw new Error(
    "Use verify-full TLS, or disable without a certificate only for a loopback SSH tunnel/local DB",
  );
}
type DatabaseConnection = DatabaseTransport & {
  port: number;
  database: string;
  username: string;
  password: pulumi.Input<string>;
};
export interface WorkerLogin extends WorkerDefinition {
  password: pulumi.Input<string>;
}

// Cover every Rust pool for a login, plus the sandbox LISTEN connection.
const minimumConnectionLimits: Record<WorkerProfile, number> = {
  github: 5,
  instance_worker: 12,
  ingress: 24,
  artifact_builder: 5,
  publisher: 5,
};

export function workerConnectionLimit(profile: WorkerProfile, requested: number): number {
  return Math.max(requested, minimumConnectionLimits[profile]);
}

export function createWorkerPassword(worker: WorkerDefinition) {
  return new random.RandomPassword(
    `${worker.name}-password`,
    {
      length: 48,
      special: false,
      keepers: { passwordVersion: String(worker.passwordVersion) },
    },
    { additionalSecretOutputs: ["result"] },
  ).result;
}

export function validateLogins(workers: readonly WorkerLogin[], connectionLimit: number) {
  if (!Number.isInteger(connectionLimit) || connectionLimit < 1 || connectionLimit > 100) {
    throw new Error("connectionLimit must be between 1 and 100");
  }
  const names = new Set<string>();
  for (const worker of workers) {
    if (
      !isWorkerLogin(worker.name) ||
      names.has(worker.name) ||
      !Object.hasOwn(workerProfiles, worker.profile)
    ) {
      throw new Error("Workers require unique ainigma_ login names and an approved profile");
    }
    names.add(worker.name);
  }
}

export function createWorkerLogins(
  db: DatabaseConnection,
  workers: readonly WorkerLogin[],
  connectionLimit = 10,
) {
  if (Object.keys(process.env).some((key) => key.startsWith("PG")))
    throw new Error(
      "Unset ambient PG* variables; this stack uses explicit PostgreSQL configuration",
    );
  databaseTransport(db.host, db.sslmode, db.sslrootcert);
  validateLogins(workers, connectionLimit);
  const provider = new postgresql.Provider("worker-database", {
    ...db,
    password: pulumi.secret(db.password),
    superuser: false,
    connectTimeout: 10,
    maxConnections: 2,
  });
  const environment = {
    PGHOST: db.host,
    PGPORT: String(db.port),
    PGDATABASE: db.database,
    PGUSER: db.username,
    PGPASSWORD: pulumi.secret(db.password),
    PGSSLMODE: db.sslmode,
    ...(db.sslrootcert === undefined ? {} : { PGSSLROOTCERT: db.sslrootcert }),
    PGCONNECT_TIMEOUT: "10",
    PGAPPNAME: "ainigma-worker-login-check",
    PGOPTIONS: "-c search_path=pg_catalog -c statement_timeout=30000 -c lock_timeout=10000",
  };
  const policy = readFileSync(new URL("../worker-logins/check.sql", import.meta.url), "utf8");
  // Deliberately rerun checks on every update, even when native Role inputs have
  // not changed: direct ACL/ownership drift is outside the provider's model.
  const auditRun = new Date().toISOString();
  return workers.map((worker) => {
    const capability = workerProfiles[worker.profile].capability;
    const check = (finalize: boolean, dependsOn: pulumi.Resource[] = []) => {
      // Only validated identifiers/constant profile names enter this command.
      // Passwords stay in the secret environment, never shell/psql arguments.
      const command = `psql -X -q -w -v ON_ERROR_STOP=1 -v worker=${worker.name} -v capability=${capability} -v finalize=${finalize}`;
      return new local.Command(
        `${worker.name}-${finalize ? "permissions" : "preflight"}`,
        {
          create: command,
          update: command,
          stdin: policy,
          environment,
          triggers: [auditRun],
          addPreviousOutputInEnv: false,
          logging: local.Logging.None,
        },
        { dependsOn, additionalSecretOutputs: ["stdout", "stderr"] },
      );
    };
    const preflight = check(false);
    const role = new postgresql.Role(
      worker.name,
      {
        name: worker.name,
        login: true,
        inherit: true,
        roles: [capability],
        superuser: false,
        createDatabase: false,
        createRole: false,
        replication: false,
        bypassRowLevelSecurity: false,
        connectionLimit: workerConnectionLimit(worker.profile, connectionLimit),
        validUntil: "infinity",
        password: pulumi.secret(worker.password).apply((password) => {
          if (password.length < 32)
            throw new Error("Worker passwords must contain at least 32 characters");
          return password;
        }),
        skipReassignOwned: true,
      },
      { provider, dependsOn: [preflight], protect: true, retainOnDelete: true },
    );
    const permissions = check(true, [role]);
    return pulumi.all([role.name, permissions.id]).apply(([name]) => name);
  });
}
