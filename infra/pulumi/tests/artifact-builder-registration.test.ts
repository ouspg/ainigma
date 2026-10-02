import assert from "node:assert/strict";
import test from "node:test";
import {
  artifactBuilderRegistrationSql,
  configuredArtifactBuilderRegistration,
} from "../src/artifact-builder-registration.ts";
import type { WorkerDefinition } from "../src/worker-secrets.ts";

const workers: WorkerDefinition[] = [
  {
    name: "ainigma_artifact_builder_staging_host01",
    profile: "artifact_builder",
    passwordVersion: 1,
  },
  {
    name: "ainigma_instance_worker_staging_host01",
    profile: "instance_worker",
    passwordVersion: 1,
  },
];
const registration = {
  hostId: "62a90f4c-2d0a-43a6-b10a-acb6640addd1",
  login: workers[0]?.name,
  label: "staging artifact builder host 01",
  support: [
    {
      backend: "instance",
      versionRange: "1.0.1",
      capabilities: [],
      labels: { "isolation.profile": "setuid-exercise" },
    },
    { backend: "artifact", versionRange: "1.0.2", capabilities: [], labels: {} },
  ],
};

void test("artifact builder registration binds only its login and exact supported versions", () => {
  const configured = configuredArtifactBuilderRegistration(registration, workers);
  assert.ok(configured);
  const sql = artifactBuilderRegistrationSql(configured);
  assert.match(sql, /register_worker_host/);
  assert.match(sql, /'artifact_builder'::private.worker_kind/);
  assert.match(sql, /register_worker_assignment_support/);
  assert.match(sql, /'1\.0\.1'/);
  assert.match(sql, /'1\.0\.2'/);
  assert.match(sql, /setuid-exercise/);
  assert.ok(!sql.includes("undefined"));
});

void test("artifact builder registration rejects wrong roles and ambiguous support", () => {
  assert.equal(configuredArtifactBuilderRegistration(undefined, workers), null);
  assert.throws(
    () =>
      configuredArtifactBuilderRegistration({ ...registration, login: workers[1]?.name }, workers),
    /host identity/,
  );
  assert.throws(
    () =>
      configuredArtifactBuilderRegistration(
        { ...registration, support: [registration.support[0], registration.support[0]] },
        workers,
      ),
    /support entries must be unique/,
  );
  assert.throws(
    () =>
      configuredArtifactBuilderRegistration(
        { ...registration, support: [{ ...registration.support[0], versionRange: "*" }] },
        workers,
      ),
    /support is invalid|nonempty and unique/,
  );
});
