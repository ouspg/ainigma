import assert from "node:assert/strict";
import test from "node:test";
import {
  challengeRegistrationSql,
  configuredChallengeRegistration,
} from "../src/challenge-registration.ts";
import type { WorkerDefinition } from "../src/worker-secrets.ts";

const definitions: WorkerDefinition[] = [
  { name: "ainigma_ingress_staging_host01", profile: "ingress", passwordVersion: 1 },
  {
    name: "ainigma_instance_worker_staging_host01",
    profile: "instance_worker",
    passwordVersion: 1,
  },
];
const value = {
  ingress: {
    hostId: "10000000-0000-4000-8000-000000000001",
    login: definitions[0]?.name,
    label: "staging ingress",
    uid: 620,
  },
  workers: [
    {
      hostId: "20000000-0000-4000-8000-000000000001",
      login: definitions[1]?.name,
      label: "offering worker",
      courseId: "30000000-0000-4000-8000-000000000001",
      endpointId: "40000000-0000-4000-8000-000000000001",
      endpointGeneration: "50000000-0000-4000-8000-000000000001",
      enabled: false,
      socketPath: "/run/ainigma-challenge/worker.sock",
      uid: 621,
      support: [{ backend: "instance", versionRange: "1.0.1", capabilities: [], labels: {} }],
    },
  ],
};

void test("challenge registrations validate stable identities before SQL generation", () => {
  const registration = configuredChallengeRegistration(value, definitions);
  assert.ok(registration);
  const sql = challengeRegistrationSql(registration);
  assert.match(sql, /register_ingress_host/);
  assert.match(sql, /register_worker_host/);
  assert.match(sql, /register_worker_assignment_support/);
  assert.match(sql, /register_worker_ingress_endpoint/);
  assert.match(sql, /set_worker_ingress_endpoint_enabled/);
  assert.match(sql, /bind_ingress_worker_endpoint/);
  assert.match(sql, /false\);/);
  assert.ok(!sql.includes("undefined"));
});

void test("challenge registrations fail closed on mismatched or duplicate identity", () => {
  assert.equal(configuredChallengeRegistration(undefined, definitions), null);
  assert.throws(
    () =>
      configuredChallengeRegistration(
        { ...value, ingress: { ...value.ingress, uid: -1 } },
        definitions,
      ),
    /ingress identity/,
  );
  assert.throws(
    () =>
      configuredChallengeRegistration(
        {
          ...value,
          workers: [value.workers[0], { ...value.workers[0] }],
        },
        definitions,
      ),
    /unique/,
  );
  assert.throws(
    () =>
      configuredChallengeRegistration(
        {
          ...value,
          workers: [{ ...value.workers[0], login: definitions[0]?.name }],
        },
        definitions,
      ),
    /sandbox worker/,
  );
  assert.throws(
    () =>
      configuredChallengeRegistration(
        {
          ...value,
          workers: [{ ...value.workers[0], enabled: "yes" }],
        },
        definitions,
      ),
    /enabled state/,
  );
});

void test("SQL literals are escaped without allowing command interpolation", () => {
  const registration = configuredChallengeRegistration(
    { ...value, ingress: { ...value.ingress, label: "worker's ingress" } },
    definitions,
  );
  assert.ok(registration);
  assert.match(challengeRegistrationSql(registration), /worker''s ingress/);
});
