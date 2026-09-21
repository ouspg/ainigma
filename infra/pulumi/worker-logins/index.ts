// Main program for the independent `ainigma-worker-logins` Pulumi project.
// From infra/pulumi/worker-logins, establish the documented DB connection and
// run `pulumi preview`/`pulumi up`; afterward run the worker-secret sync command.
import * as pulumi from "@pulumi/pulumi";
import {
  createWorkerPassword,
  createWorkerLogins,
  databaseTransport,
  configuredWorkers,
} from "../src/worker-logins.ts";
import { workerEnvironment } from "../src/worker-secrets.ts";
import {
  configuredChallengeRegistration,
  createChallengeRegistration,
} from "../src/challenge-registration.ts";

const config = new pulumi.Config();
const database = new pulumi.Config("postgresql");
const environment = workerEnvironment(pulumi.getStack());
const infrastructure = new pulumi.StackReference(
  config.require("infrastructureStack"),
);
const databasePrivateIpv4 = infrastructure.requireOutput("databasePrivateIpv4");
const definitions = configuredWorkers(config.requireObject<unknown>("workers"));
const workers = definitions.map((worker) => ({
  ...worker,
  password: createWorkerPassword(worker),
}));
const db = {
  ...databaseTransport(
    database.require("host"),
    database.get("sslmode"),
    database.get("sslrootcert"),
  ),
  port: database.getNumber("port") ?? 5432,
  database: database.get("database") ?? "postgres",
  username: database.get("username") ?? "postgres",
  password: database.requireSecret("password"),
};

export const loginNames = createWorkerLogins(
  db,
  workers,
  config.getNumber("connectionLimit") ?? 10,
);

const challengeRegistration = configuredChallengeRegistration(
  config.getObject<unknown>("challengeRouting"),
  definitions,
);
export const challengeRegistrationId = createChallengeRegistration(
  challengeRegistration,
  {
    PGHOST: db.host,
    PGPORT: String(db.port),
    PGDATABASE: db.database,
    PGUSER: db.username,
    PGPASSWORD: pulumi.secret(db.password),
    PGSSLMODE: db.sslmode,
    ...(db.sslrootcert === undefined ? {} : { PGSSLROOTCERT: db.sslrootcert }),
    PGCONNECT_TIMEOUT: "10",
    PGAPPNAME: "ainigma-challenge-registration",
    PGOPTIONS:
      "-c search_path=pg_catalog -c statement_timeout=30000 -c lock_timeout=10000",
  },
  loginNames,
)?.id;

export const workerSecrets = pulumi.secret(
  pulumi.all({
    environment,
    databasePrivateIpv4,
    credentials: pulumi.all(workers.map((worker) => pulumi.all(worker))),
  }),
);
