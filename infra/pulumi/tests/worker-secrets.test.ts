import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHmac } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import test from "node:test";
import { createWorkerPassword } from "../src/worker-logins.ts";
import { artifactStorageToken, syncWorkerSecretFiles } from "../src/worker-secret-files.ts";
import {
  publisherDatabaseUrl,
  workerDatabaseUrl,
  workerSecretPath,
  type WorkerCredential,
} from "../src/worker-secrets.ts";
import { createSopsTestKey, testWorkspace } from "./workspace.ts";

const worker: WorkerCredential = {
  name: "ainigma_instance_worker_staging_host01",
  profile: "instance_worker",
  passwordVersion: 1,
  password: "reserved:/?#[]@!$&'()*+,;=".repeat(2),
};

void test("artifact Storage tokens carry only the scoped upload identity", () => {
  const secret = "test-jwt-secret-that-is-at-least-32-bytes";
  const login = "ainigma_artifact_builder_staging_host01";
  const first = artifactStorageToken(secret, login);
  const second = artifactStorageToken(secret, login);
  assert.equal(first, second, "host credentials are deterministic for idempotent SOPS sync");
  const parts = first.split(".");
  assert.equal(parts.length, 3);
  const [header, payload, signature] = parts as [string, string, string];
  assert.deepEqual(JSON.parse(Buffer.from(header, "base64url").toString("utf8")), {
    alg: "HS256",
    typ: "JWT",
  });
  const claims = JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
  assert.equal(claims.role, "ainigma_artifact_storage_uploader");
  assert.equal(claims.worker_login, login);
  assert.match(claims.sub, /^[0-9a-f-]{36}$/);
  assert.equal(claims.exp, 4_102_444_800);
  assert.equal(
    signature,
    createHmac("sha256", secret).update(`${header}.${payload}`).digest("base64url"),
  );
  assert.throws(() => artifactStorageToken("short", login), /Invalid/);
  assert.throws(() => artifactStorageToken(secret, "postgres"), /Invalid/);
});

void test("worker URLs use the private session pooler and isolate secret files", () => {
  const url = new URL(workerDatabaseUrl(worker, "10.0.0.3", "ainigma-v1", "postgres"));
  assert.equal(decodeURIComponent(url.username), `${worker.name}.ainigma-v1`);
  assert.equal(decodeURIComponent(url.password), worker.password);
  assert.equal(url.host, "10.0.0.3:5432");
  assert.equal(url.searchParams.get("sslmode"), "disable");
  assert.equal(
    workerSecretPath("/repo", "staging", worker),
    `/repo/infra/nix/secrets/workers/staging/worker/${worker.name}.yaml`,
  );
  assert.equal(
    new URL(workerDatabaseUrl({ ...worker, profile: "github" }, "10.0.0.3", "tenant", "postgres"))
      .hostname,
    "127.0.0.1",
  );
  for (const [address, tenant, database] of [
    ["invalid", "tenant", "postgres"],
    ["10.0.0.3", "bad tenant", "postgres"],
    ["10.0.0.3", "tenant", "bad/database"],
  ] as const)
    assert.throws(() => workerDatabaseUrl(worker, address, tenant, database), /Invalid/);
});

void test("publisher URLs use a direct restricted login through the operator tunnel", () => {
  const publisher = {
    ...worker,
    name: "ainigma_publisher_staging",
    profile: "publisher" as const,
  };
  const url = new URL(
    publisherDatabaseUrl(publisher, {
      host: "127.0.0.1",
      port: 15_432,
      database: "postgres",
      sslmode: "disable",
    }),
  );
  assert.equal(url.username, publisher.name);
  assert.equal(decodeURIComponent(url.password), publisher.password);
  assert.equal(url.host, "127.0.0.1:15432");
  assert.equal(url.searchParams.get("sslmode"), "disable");
  assert.throws(
    () =>
      publisherDatabaseUrl(publisher, {
        host: "10.0.0.3",
        port: 5432,
        database: "postgres",
        sslmode: "disable",
      }),
    /loopback tunnel/,
  );
  assert.throws(
    () => workerDatabaseUrl(publisher, "10.0.0.3", "tenant", "postgres"),
    /Operator credentials/,
  );
  assert.throws(() => workerSecretPath("/repo", "staging", publisher), /Operator credentials/);
});

void test(
  "generated password persists until its explicit version changes",
  {
    skip: process.env["PULUMI_INTEGRATION_TESTS"] !== "1",
    timeout: 120_000,
  },
  async (t) => {
    const workspace = testWorkspace(t);
    let passwordVersion = 1;
    const stack = await workspace.createStack("password", async () => ({
      password: createWorkerPassword({ ...worker, passwordVersion }),
    }));
    const first = await stack.up();
    const second = await stack.up();
    assert.equal(first.outputs["password"]?.value, second.outputs["password"]?.value);
    assert.equal(first.outputs["password"]?.secret, true);
    assert.ok(
      !workspace
        .cli("stack", "export", "--stack", "password")
        .includes(String(first.outputs["password"]?.value)),
    );
    passwordVersion = 2;
    const rotated = await stack.up();
    assert.notEqual(rotated.outputs["password"]?.value, first.outputs["password"]?.value);
  },
);

void test(
  "SOPS synchronization creates one idempotent encrypted file per login",
  {
    skip: process.env["SOPS_INTEGRATION_TESTS"] !== "1",
  },
  (t) => {
    const { directory } = testWorkspace(t);
    const infra = join(directory, "infra");
    mkdirSync(join(infra, "nix"), { recursive: true });
    const { key, recipient } = createSopsTestKey(directory);
    writeFileSync(
      join(infra, ".sops.yaml"),
      `creation_rules:\n  - path_regex: supabase\\.staging\\.env$\n    encrypted_regex: ^JWT_SECRET$\n    age: ${recipient}\n  - path_regex: workers/.+\\.yaml$\n    encrypted_regex: ^(DATABASE_URL|AINIGMA_SANDBOX_WORKER_DATABASE_URL|AINIGMA_INGRESS_DATABASE_URL|AINIGMA_ARTIFACT_STORAGE_TOKEN|FLAG_SALT)$\n    age: ${recipient}\n`,
    );
    const settingsPath = join(infra, "nix/supabase.staging.env");
    writeFileSync(
      settingsPath,
      "POSTGRES_DB=postgres\nPOOLER_TENANT_ID=test-tenant\nSUPABASE_PUBLIC_URL=https://supabase.test.invalid\nSUPABASE_PUBLISHABLE_KEY=sb_publishable_test\nJWT_SECRET=test-jwt-secret-that-is-at-least-32-bytes\n",
    );
    const previousKey = process.env["SOPS_AGE_KEY_FILE"];
    const previousPepper = process.env["AINIGMA_VERIFIER_PEPPER_KEY_ID"];
    process.env["SOPS_AGE_KEY_FILE"] = key;
    process.env["AINIGMA_VERIFIER_PEPPER_KEY_ID"] = "f00ba4a5-26d4-47b2-8f60-13a374e2c10f";
    t.after(() => {
      if (previousKey === undefined) delete process.env["SOPS_AGE_KEY_FILE"];
      else process.env["SOPS_AGE_KEY_FILE"] = previousKey;
      if (previousPepper === undefined) delete process.env["AINIGMA_VERIFIER_PEPPER_KEY_ID"];
      else process.env["AINIGMA_VERIFIER_PEPPER_KEY_ID"] = previousPepper;
    });
    execFileSync("sops", ["encrypt", "--in-place", settingsPath], {
      cwd: directory,
      env: { ...process.env, SOPS_CONFIG: join(infra, ".sops.yaml") },
      stdio: "pipe",
    });
    const bundle = {
      environment: "staging",
      databasePrivateIpv4: "10.0.0.3",
      credentials: [
        worker,
        {
          ...worker,
          name: "ainigma_external_access_worker_staging",
          profile: "github" as const,
        },
        {
          ...worker,
          name: "ainigma_ingress_staging_host01",
          profile: "ingress" as const,
        },
        {
          ...worker,
          name: "ainigma_artifact_builder_staging_host01",
          profile: "artifact_builder" as const,
        },
        {
          ...worker,
          name: "ainigma_publisher_staging",
          profile: "publisher" as const,
        },
      ],
    };
    const paths = syncWorkerSecretFiles(bundle, directory);
    assert.equal(paths.length, 4, "publisher credentials must not enter host SOPS files");
    const encrypted = paths.map((path) => readFileSync(path, "utf8"));
    assert.ok(
      encrypted.every(
        (contents) => contents.includes("ENC[AES256_GCM") && !contents.includes(worker.password),
      ),
    );
    syncWorkerSecretFiles(bundle, directory);
    assert.deepEqual(
      paths.map((path) => readFileSync(path, "utf8")),
      encrypted,
    );
    for (const path of paths) {
      const plaintext = execFileSync("sops", ["decrypt", path], {
        encoding: "utf8",
      });
      assert.equal(plaintext.match(/DATABASE_URL/g)?.length, 1);
      if (path.includes("artifact_builder")) {
        assert.equal(plaintext.match(/SUPABASE_URL/g)?.length, 1);
        assert.equal(plaintext.match(/SUPABASE_PUBLISHABLE_KEY/g)?.length, 1);
        assert.equal(plaintext.match(/AINIGMA_ARTIFACT_STORAGE_TOKEN/g)?.length, 1);
        const salt = plaintext.match(/FLAG_SALT: ([0-9a-f]{64})/)?.[1];
        assert.ok(salt);
        assert.ok(!readFileSync(path, "utf8").includes(salt));
        assert.match(plaintext, /PEPPER_KEY_ID: f00ba4a5-26d4-47b2-8f60-13a374e2c10f/);
        assert.ok(!plaintext.includes("test-jwt-secret-that-is-at-least-32-bytes"));
      }
    }
  },
);
