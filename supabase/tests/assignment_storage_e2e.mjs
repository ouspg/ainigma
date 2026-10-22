// Run manually: vp run supabase:test:storage
//
// Clones the current local database, verifies its private Storage contract,
// starts temporary Storage and PostgREST APIs against that clone, and removes every
// database/container/volume it created. The development database and its
// object volume are never written.
import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes, randomUUID } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, request as httpRequest } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { execFile, spawnSync } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

const databaseContainer = process.env.SUPABASE_DB_CONTAINER || "supabase_db_supabase";
const sourceStorageContainer =
  process.env.SUPABASE_STORAGE_CONTAINER || "supabase_storage_supabase";
const sourceRestContainer = process.env.SUPABASE_REST_CONTAINER || "supabase_rest_supabase";
const suffix = `${process.pid}_${randomUUID().replaceAll("-", "").slice(0, 8)}`;
const database = `ainigma_assignment_storage_${suffix}`;
const storageContainer = `ainigma-storage-test-${suffix}`;
const restContainer = `ainigma-rest-test-${suffix}`;
const storageVolume = `ainigma_storage_test_${suffix}`;
const uploaderRole = "ainigma_artifact_storage_uploader";
const e2eLogin = `ainigma_week4_${suffix}`;
let databaseCreated = false;
let containerCreated = false;
let restContainerCreated = false;
let volumeCreated = false;
let uploaderRoleExisted = false;
let e2eLoginCreated = false;
let storageProxy;

function run(command, args, input = "", options = {}) {
  const result = spawnSync(command, args, {
    input,
    encoding: "utf8",
    maxBuffer: 128 * 1024 * 1024,
    ...options,
  });
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || `${command} failed`);
  }
  return result.stdout;
}

function docker(args, input = "") {
  return run("docker", args, input);
}

function psql(query, target = database, user = "postgres") {
  return docker(
    [
      "exec",
      "-i",
      databaseContainer,
      "psql",
      "-X",
      "-qAt",
      "-U",
      user,
      "-d",
      target,
      "-v",
      "ON_ERROR_STOP=1",
    ],
    query,
  );
}

function sqlFile(path) {
  return readFileSync(new URL(path, import.meta.url), "utf8");
}

function testFixture(path) {
  const authContext = sqlFile("./fixtures/auth_context.sql");
  const identities = sqlFile("./fixtures/seed_identities.sql").replace(
    "\\ir auth_context.sql",
    authContext,
  );
  return sqlFile(path)
    .replace("\\ir fixtures/table_security.sql", sqlFile("./fixtures/table_security.sql"))
    .replace("\\ir fixtures/assignment_catalog.sql", sqlFile("./fixtures/assignment_catalog.sql"))
    .replace("\\ir fixtures/seed_identities.sql", identities)
    .replace("\\ir ../tests/fixtures/seed_identities.sql", identities);
}

function base64url(value) {
  return Buffer.from(value).toString("base64url");
}

function signJwt(secret, claims) {
  const header = base64url(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const payload = base64url(JSON.stringify(claims));
  const signature = createHmac("sha256", secret).update(`${header}.${payload}`).digest("base64url");
  return `${header}.${payload}.${signature}`;
}

async function proxyStorageApi(origin) {
  const server = createServer((request, response) => {
    if (!request.url?.startsWith("/storage/v1/")) {
      response.writeHead(404).end();
      return;
    }
    const upstream = new URL(request.url.slice("/storage/v1".length), origin);
    const forwarded = httpRequest(
      upstream,
      {
        method: request.method,
        headers: { ...request.headers, host: upstream.host },
      },
      (upstreamResponse) => {
        response.writeHead(upstreamResponse.statusCode, upstreamResponse.headers);
        upstreamResponse.pipe(response);
      },
    );
    forwarded.on("error", (error) => response.destroy(error));
    request.pipe(forwarded);
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  return {
    server,
    origin: `http://127.0.0.1:${server.address().port}`,
  };
}

function solveWeek4(binary, ciphertext) {
  for (let offset = 0; offset + 32 <= binary.length; offset += 1) {
    const candidate = binary.subarray(offset, offset + 32).toString("ascii");
    if (!/^[0-9a-f]{32}$/i.test(candidate)) continue;
    const key = Buffer.from([...candidate].reverse().join(""), "hex");
    const answer = Buffer.from(ciphertext, "binary").map(
      (byte, index) => byte ^ key[index % key.length],
    );
    const flag = answer.toString("utf8");
    if (/^flag\{[0-9a-f]{32}\}$/.test(flag)) return flag;
  }
  throw new Error("could not recover the generated flag from the downloaded ELF and ciphertext");
}

function decodeClaims(token) {
  return JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8"));
}

async function waitForStorage(origin) {
  let lastError;
  for (let attempt = 0; attempt < 80; attempt += 1) {
    try {
      const response = await fetch(`${origin}/status`);
      if (response.ok) return;
      lastError = new Error(`Storage health returned ${response.status}`);
    } catch (error) {
      lastError = error;
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw lastError || new Error("Storage API did not become ready");
}

function authHeaders(apiKey, token, extra = {}) {
  return {
    apikey: apiKey,
    authorization: `Bearer ${token}`,
    ...extra,
  };
}

try {
  uploaderRoleExisted =
    psql(
      `select exists(select 1 from pg_roles where rolname='${uploaderRole}');`,
      "postgres",
      "supabase_admin",
    ).trim() === "t";
  assert.equal(
    psql(
      `select count(*) from pg_database where datname='${database}';`,
      "postgres",
      "supabase_admin",
    ).trim(),
    "0",
  );
  psql(`create database ${database};`, "postgres", "supabase_admin");
  databaseCreated = true;

  const dump = docker([
    "exec",
    "-i",
    databaseContainer,
    "pg_dump",
    "-U",
    "supabase_admin",
    "-d",
    "postgres",
    "--exclude-schema=cron",
    "--exclude-extension=pg_cron",
    "--no-publications",
    "--no-subscriptions",
  ]);
  psql(dump, database, "supabase_admin");
  psql(
    `grant connect on database ${database} to postgres, supabase_storage_admin, authenticator;`,
    "postgres",
    "supabase_admin",
  );
  psql(readFileSync(new URL("../roles.sql", import.meta.url), "utf8"), database, "supabase_admin");
  // The clone installs the Vault extension fresh, which re-creates the platform's
  // grants to service_role. Vault is owned by supabase_admin, so only that owner
  // can narrow them; mirror the owner-applied step a deployment runs.
  psql(
    readFileSync(new URL("../vault_access.sql", import.meta.url), "utf8"),
    database,
    "supabase_admin",
  );

  // Give the seed its own unpublished course in the clone. The developer may
  // have an older sealed contract locally; this test must not rewrite it.
  const seedCourseKey = "storage-course-e2e";
  const bootstrapReleaseId = randomUUID();
  const week4ReleaseId = randomUUID();
  const courseSeed = sqlFile("../course-seeds/software-hardware-security.sql")
    .replaceAll("software-hardware-security", seedCourseKey)
    .replaceAll("60000000-0000-0000-0000-000000000003", bootstrapReleaseId)
    .replaceAll("60000000-0000-0000-0000-000000000004", week4ReleaseId)
    .replaceAll("88000103", "88000903");

  // Adding Week 4 and replaying the seed must preserve the Week 3 rows.
  const week3Snapshot = () =>
    psql(`
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', assignment.id,
        'version_id', assignment.assignment_version_id,
        'release_id', assignment.course_definition_release_id,
        'updated_at', assignment.updated_at,
        'generations', (select coalesce(jsonb_agg(generation.generation_id order by generation.generation_id), '[]'::jsonb)
          from private.assignment_generations as generation
          where generation.assignment_id = assignment.id),
        'submissions', (select coalesce(jsonb_agg(submission.submission_id order by submission.submission_id), '[]'::jsonb)
          from private.assignment_submissions as submission
          where submission.assignment_id = assignment.id)
      ) order by assignment.assignment_key), '[]'::jsonb)
      from private.assignments as assignment
      join public.courses as course on course.id = assignment.course_id
      where course.course_definition_key = '${seedCourseKey}'
        and course.offering_key = 'local'
        and assignment.assignment_key::text like 'shellcoding-lab3-task-%';
    `).trim();
  const personas = JSON.parse(
    readFileSync(new URL("../dev-personas.json", import.meta.url), "utf8"),
  );
  const seedArgs = [
    "exec",
    "-i",
    databaseContainer,
    "psql",
    "-X",
    "-qAt",
    "-U",
    "postgres",
    "-d",
    database,
    "-v",
    "ON_ERROR_STOP=1",
    "-v",
    `dev_personas_json=${JSON.stringify(personas)}`,
  ];
  const week4Boundary = courseSeed.indexOf("-- Publish only Week 4");
  assert(week4Boundary > 0, "course seed must separate bootstrap and Week 4 publication");
  docker(
    seedArgs,
    `${courseSeed.slice(0, week4Boundary)}\nrevoke ainigma_maintenance from postgres;\ncommit;`,
  );
  const week3Before = week3Snapshot();
  assert.equal(JSON.parse(week3Before).length, 4, "bootstrap must create all four Week 3 tasks");
  docker(seedArgs, courseSeed);
  assert.equal(week3Snapshot(), week3Before, "Week 4 publication changed existing Week 3 state");
  docker(seedArgs, courseSeed);
  assert.equal(week3Snapshot(), week3Before, "idempotent seed retry changed Week 3 state");
  assert.equal(
    psql(`select count(*) from private.assignments as assignment
      join public.courses as course on course.id = assignment.course_id
      join private.assignment_versions as version on version.id = assignment.assignment_version_id
      where course.course_definition_key = '${seedCourseKey}'
        and course.offering_key = 'local'
        and assignment.assignment_key in ('week4-malware-task-1', 'week4-malware-task-2')
        and version.assignment_version = '1.0.2'
        and assignment.course_definition_release_id = '${week4ReleaseId}';`).trim(),
    "2",
  );
  console.log("PASS: Week 4 seed and retry preserve all existing Week 3 assignment state");

  const storageSchemaPresent =
    psql(
      "select to_regprocedure('private.can_upload_assignment_download_object(text,text)') is not null;",
    ).trim() === "t";
  assert(storageSchemaPresent, "current schema must contain the private Storage upload contract");

  const lookupIndexPresent =
    psql(
      "select to_regclass('private.assignment_generation_outputs_download_object_ref_key') is not null;",
    ).trim() === "t";
  assert(lookupIndexPresent, "current schema must contain the download object lookup index");
  psql(`
    insert into storage.buckets (id, name, public, file_size_limit)
    values ('assignment-downloads', 'assignment-downloads', false, 52428800)
    on conflict (id) do update
      set public = excluded.public, file_size_limit = excluded.file_size_limit;
  `);

  for (const test of [
    "./13_assignment_artifact_builder_authorization.test.sql",
    "./18_assignment_worker_delivery.test.sql",
    "./21_database_security_invariants.test.sql",
  ]) {
    const output = psql(testFixture(test));
    assert(!output.includes("not ok"), `${test} failed:\n${output}`);
  }
  console.log("PASS: focused SQL authorization and output-shape tests");

  const delivery = testFixture("./18_assignment_worker_delivery.test.sql");
  const marker = "-- STORAGE_E2E_BUILD_CLAIM_READY";
  const boundary = delivery.indexOf(marker);
  assert(boundary > 0, "Storage setup boundary must exist");
  const setupOutput = psql(`${delivery.slice(0, boundary)}\ncommit;`);
  assert(!setupOutput.includes("not ok"), `Storage setup failed:\n${setupOutput}`);

  const context = JSON.parse(
    psql(`
      select json_build_object(
        'generation_id', generation.generation_id,
        'operation_id', operation.operation_id,
        'lease_token', operation.lease_token,
        'profile_id', generation.profile_id,
        'assignment_id', generation.assignment_id,
        'course_id', generation.course_id,
        'pepper_id', (
          select pepper_key_id from private.assignment_verifier_peppers
          where status='active' order by created_at desc limit 1
        ),
        'owner_auth_id', (
          select auth_user_id from private.auth_user_links
          where profile_id=generation.profile_id
        )
      )
      from private.assignment_generation_operations operation
      join private.assignment_generations generation
        on generation.generation_id=operation.generation_id
      where operation.operation_kind='build_assignment_artifact'
        and operation.status='claimed'
      order by operation.claimed_at
      limit 1;
    `),
  );
  const otherAuthId = psql(`
    select user_id from private.auth_identities
    where user_id <> '${context.owner_auth_id}'::uuid
    order by user_id limit 1;
  `).trim();
  assert(otherAuthId, "another Auth identity is required");

  const sourceStorage = JSON.parse(docker(["inspect", sourceStorageContainer]))[0];
  const environment = new Map(
    sourceStorage.Config.Env.map((entry) => {
      const split = entry.indexOf("=");
      return [entry.slice(0, split), entry.slice(split + 1)];
    }),
  );
  const jwtSecret = environment.get("AUTH_JWT_SECRET");
  const apiKey = environment.get("ANON_KEY");
  const sourceDatabaseUrl = environment.get("DATABASE_URL");
  assert(jwtSecret && apiKey && sourceDatabaseUrl, "Storage container credentials are incomplete");
  const disposableDatabaseUrl = new URL(sourceDatabaseUrl);
  disposableDatabaseUrl.pathname = `/${database}`;
  environment.set("DATABASE_URL", disposableDatabaseUrl.toString());
  environment.set("FILE_STORAGE_BACKEND_PATH", "/mnt");

  docker(["volume", "create", storageVolume]);
  volumeCreated = true;
  const network = Object.keys(sourceStorage.NetworkSettings.Networks)[0];
  const runArgs = [
    "run",
    "-d",
    "--name",
    storageContainer,
    "--network",
    network,
    "-p",
    "127.0.0.1::5000",
    "-v",
    `${storageVolume}:/mnt`,
  ];
  for (const [name, value] of environment) runArgs.push("-e", `${name}=${value}`);
  runArgs.push(sourceStorage.Config.Image);
  docker(runArgs);
  containerCreated = true;
  const published = docker(["port", storageContainer, "5000/tcp"]).trim();
  const port = published.slice(published.lastIndexOf(":") + 1);
  assert.match(port, /^\d+$/);
  const origin = `http://127.0.0.1:${port}`;
  await waitForStorage(origin);
  storageProxy = await proxyStorageApi(origin);

  const sourceRest = JSON.parse(docker(["inspect", sourceRestContainer]))[0];
  const restEnvironment = new Map(
    sourceRest.Config.Env.map((entry) => {
      const split = entry.indexOf("=");
      return [entry.slice(0, split), entry.slice(split + 1)];
    }),
  );
  const restSigningKeys = JSON.parse(restEnvironment.get("PGRST_JWT_SECRET")).keys;
  assert(
    restSigningKeys.some(
      (key) =>
        key.kty === "oct" && Buffer.from(key.k, "base64url").equals(Buffer.from(jwtSecret, "utf8")),
    ),
    "PostgREST and Storage must accept the same local symmetric signing key",
  );
  const restDatabaseUrl = new URL(restEnvironment.get("PGRST_DB_URI"));
  restDatabaseUrl.pathname = `/${database}`;
  restEnvironment.set("PGRST_DB_URI", restDatabaseUrl.toString());
  const restRunArgs = [
    "run",
    "-d",
    "--name",
    restContainer,
    "--network",
    network,
    "-p",
    "127.0.0.1::3000",
  ];
  for (const [name, value] of restEnvironment) restRunArgs.push("-e", `${name}=${value}`);
  restRunArgs.push(sourceRest.Config.Image);
  docker(restRunArgs);
  restContainerCreated = true;
  const restPortMapping = docker(["port", restContainer, "3000/tcp"]).trim();
  const restPort = restPortMapping.match(/:(\d+)$/)?.[1];
  assert(restPort, `cannot determine disposable PostgREST port: ${restPortMapping}`);
  const restOrigin = `http://127.0.0.1:${restPort}`;
  let restReady = false;
  for (let attempt = 0; attempt < 80; attempt += 1) {
    try {
      const response = await fetch(restOrigin);
      if (response.status < 500) {
        restReady = true;
        break;
      }
    } catch {
      // The container may not have bound its local port yet.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  assert(restReady, "disposable PostgREST did not become ready");

  const now = Math.floor(Date.now() / 1000);
  const baseClaims = decodeClaims(apiKey);
  const workerToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: randomUUID(),
    role: uploaderRole,
    worker_login: "postgres",
    iat: now,
    exp: now + 600,
  });
  const wrongWorkerToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: randomUUID(),
    role: uploaderRole,
    worker_login: "not-the-lease-owner",
    iat: now,
    exp: now + 600,
  });
  const ownerToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: context.owner_auth_id,
    role: "authenticated",
    iat: now,
    exp: now + 600,
  });
  const otherToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: otherAuthId,
    role: "authenticated",
    iat: now,
    exp: now + 600,
  });

  const body = Buffer.from(`assignment download ${suffix}\n`);
  const digest = createHash("sha256").update(body).digest("hex");
  const outputKey = "e2e-download";
  const objectName = `${context.generation_id}/${outputKey}/${digest}`;
  const objectUrl = `${origin}/object/assignment-downloads/${objectName}`;
  const signObjectUrl = `${origin}/object/sign/assignment-downloads/${objectName}`;
  const unregisteredObjectUrl = `${origin}/object/assignment-downloads/${context.generation_id}/unregistered/${digest}`;
  const upload = () =>
    fetch(objectUrl, {
      method: "POST",
      headers: authHeaders(apiKey, workerToken, {
        "content-type": "application/octet-stream",
        "x-upsert": "false",
      }),
      body,
    });
  const signObject = (token) =>
    fetch(signObjectUrl, {
      method: "POST",
      headers: authHeaders(apiKey, token, {
        "content-type": "application/json",
      }),
      body: JSON.stringify({ expiresIn: 60 }),
    });

  let response = await fetch(
    `${origin}/object/assignment-downloads/${context.generation_id}/wrong/${digest}`,
    {
      method: "POST",
      headers: authHeaders(apiKey, wrongWorkerToken, {
        "content-type": "application/octet-stream",
        "x-upsert": "false",
      }),
      body,
    },
  );
  assert(!response.ok, "a different worker identity must not upload");

  response = await upload();
  assert(response.ok, `scoped upload failed: ${response.status} ${await response.text()}`);
  response = await upload();
  const duplicateBody = await response.text();
  assert(
    [400, 409].includes(response.status) && /duplicate|exists/i.test(duplicateBody),
    `immutable retry must report a duplicate, got ${response.status} ${duplicateBody}`,
  );
  response = await fetch(unregisteredObjectUrl, {
    method: "POST",
    headers: authHeaders(apiKey, workerToken, {
      "content-type": "application/octet-stream",
      "x-upsert": "false",
    }),
    body,
  });
  assert(response.ok, "the lease holder must be able to stage another generation object");

  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(!response.ok, "learner must not download before generation readiness");
  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, workerToken),
  });
  assert(!response.ok, "upload-only worker must not read objects");

  psql(`
    begin;
    set local role ainigma_artifact_builder;
    select private.register_generated_assignment_verifier(
      '${context.operation_id}', '${context.lease_token}', 'answer',
      'storage-e2e-answer', '${context.pepper_id}'
    );
    select private.register_assignment_generation_output(
      '${context.operation_id}', '${context.lease_token}', '${outputKey}', 'download',
      'assignment.bin', 'application/octet-stream',
      '${objectName}', '${digest}', ${body.length}, null
    );
    select private.complete_assignment_artifact_build(
      '${context.operation_id}', '${context.lease_token}',
      'sha256:${"a".repeat(64)}', '${"a".repeat(64)}'
    );
    commit;
  `);

  response = await fetch(
    `${origin}/object/assignment-downloads/${context.generation_id}/after-complete/${digest}`,
    {
      method: "POST",
      headers: authHeaders(apiKey, workerToken, {
        "content-type": "application/octet-stream",
        "x-upsert": "false",
      }),
      body,
    },
  );
  assert(!response.ok, "worker upload authority must end with build completion");
  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(!response.ok, "combined download must remain hidden until its instance is ready");
  response = await signObject(ownerToken);
  assert(!response.ok, "learner must not sign a combined download before instance readiness");

  psql(`
    update private.worker_hosts
    set database_login_role='storage-e2e-builder-finished'
    where worker_host_id='71000000-0000-0000-0000-000000000001';
    insert into private.worker_hosts (
      worker_host_id, database_login_role, worker_kind, course_id, host_label
    ) values (
      '72000000-0000-0000-0000-000000000001', 'postgres', 'instance_worker',
      '${context.course_id}', 'storage-e2e-instance-worker'
    );
    select private.register_worker_assignment_support(
      '72000000-0000-0000-0000-000000000001', 'instance', '1.0.0'
    );
    begin;
    set local role ainigma_instance_worker;
    select private.start_worker_process('72000000-0000-0000-0000-000000000101');
    commit;
  `);
  const provision = JSON.parse(
    psql(`
      begin;
      set local role ainigma_instance_worker;
      select row_to_json(work)
      from private.claim_next_assignment_work(
        '72000000-0000-0000-0000-000000000101', 'provision_instance'
      ) as work;
      commit;
    `),
  );
  assert.equal(provision.claim.generation_id, context.generation_id);
  psql(`
    begin;
    set local role ainigma_instance_worker;
    select private.complete_assignment_instance_provision(
      '${provision.operation_id}', '${provision.claim.provision_lease_token}',
      '${provision.claim.instance_id}', '${provision.claim.instance_incarnation}',
      'storage-e2e-provider'
    );
    commit;
  `);

  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(response.ok, `intended learner download failed: ${response.status}`);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), body);
  response = await signObject(ownerToken);
  if (!response.ok) {
    throw new Error(`intended learner signing failed: ${response.status} ${await response.text()}`);
  }
  const signed = await response.json();
  assert.equal(typeof signed.signedURL, "string", "Storage must return a signed object URL");
  response = await fetch(new URL(signed.signedURL, origin));
  assert(response.ok, `signed learner download failed: ${response.status}`);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), body);
  response = await signObject(otherToken);
  assert(!response.ok, "another learner must not sign the object");
  response = await fetch(unregisteredObjectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(!response.ok, "an unregistered object must remain private after generation readiness");
  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, otherToken),
  });
  assert(!response.ok, "another learner must not download the object");
  response = await fetch(objectUrl, { headers: { apikey: apiKey } });
  assert(!response.ok, "anonymous caller must not download the object");

  response = await fetch(`${origin}/object/list/assignment-downloads`, {
    method: "POST",
    headers: authHeaders(apiKey, ownerToken, {
      "content-type": "application/json",
    }),
    body: JSON.stringify({ prefix: "", limit: 100, offset: 0 }),
  });
  assert(response.ok, `list endpoint failed unexpectedly: ${response.status}`);
  assert.deepEqual(await response.json(), [], "learner must not list bucket contents");
  response = await fetch(
    `${origin}/object/assignment-downloads/${context.generation_id}/learner-write/${digest}`,
    {
      method: "POST",
      headers: authHeaders(apiKey, ownerToken, {
        "content-type": "application/octet-stream",
        "x-upsert": "false",
      }),
      body,
    },
  );
  assert(!response.ok, "learner must not upload objects");
  console.log("PASS: disposable Storage API upload/download authorization");

  const e2ePassword = randomBytes(24).toString("hex");
  psql(
    `create role ${e2eLogin} login password '${e2ePassword}';
    grant ainigma_artifact_builder to ${e2eLogin};
    grant connect on database ${database} to ${e2eLogin};`,
    "postgres",
    "supabase_admin",
  );
  e2eLoginCreated = true;
  const fixture = testFixture("../test-fixtures/week4_artifact_builder_e2e.sql").replaceAll(
    "ainigma_week4_e2e",
    e2eLogin,
  );
  const fixtureOutput = psql(fixture).trim().split(/\r?\n/).at(-1);
  const week4 = JSON.parse(fixtureOutput);
  const tokenIssuedAt = Math.floor(Date.now() / 1000);
  const learnerToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: week4.owner_auth_id,
    role: "authenticated",
    iat: tokenIssuedAt,
    exp: tokenIssuedAt + 3600,
  });
  async function learnerRpc(functionName, parameters) {
    const response = await fetch(`${restOrigin}/rpc/${functionName}`, {
      method: "POST",
      headers: authHeaders(apiKey, learnerToken, {
        "content-type": "application/json",
        accept: "application/json",
      }),
      body: JSON.stringify(parameters),
    });
    if (!response.ok) {
      throw new Error(
        `${functionName} failed for learner: ${response.status} ${await response.text()}`,
      );
    }
    const rows = await response.json();
    assert(Array.isArray(rows), `${functionName} must return rows`);
    return rows;
  }
  for (const task of ["task1", "task2"]) {
    const assignmentId = week4[`${task}_assignment_id`];
    assert.match(assignmentId, /^[0-9a-f-]{36}$/i);
    const [requested] = await learnerRpc("request_assignment_generation", {
      p_assignment_id: assignmentId,
      p_assignment_version: "1.0.2",
      p_idempotency_key: `week4-${task}-artifact-e2e`,
    });
    assert.match(requested.generation_id, /^[0-9a-f-]{36}$/i);
    week4[`${task}_generation_id`] = requested.generation_id;
    assert.equal(
      psql(`select count(*) from private.assignment_generation_operations
        where generation_id='${requested.generation_id}'
          and operation_kind='build_assignment_artifact' and status='queued';`).trim(),
      "1",
      `${task} must enqueue exactly one artifact build`,
    );
    const [workspace] = await learnerRpc("get_my_assignment_workspace_status", {
      p_assignment_id: assignmentId,
    });
    assert.equal(
      workspace.workspace_state,
      "building",
      `${task} must initially appear as building to the learner`,
    );
  }
  console.log("PASS: learner requested both Week 4 artifact generations");

  const databasePortMapping = docker(["port", databaseContainer, "5432/tcp"]).trim();
  const databasePort = databasePortMapping.match(/:(\d+)$/)?.[1];
  assert(databasePort, `cannot determine host database port: ${databasePortMapping}`);
  const workerDatabaseUrl = new URL(sourceDatabaseUrl);
  workerDatabaseUrl.hostname = "127.0.0.1";
  workerDatabaseUrl.port = databasePort;
  workerDatabaseUrl.username = e2eLogin;
  workerDatabaseUrl.password = e2ePassword;
  workerDatabaseUrl.pathname = `/${database}`;

  const artifactWorkerToken = signJwt(jwtSecret, {
    iss: baseClaims.iss || "supabase",
    aud: "authenticated",
    sub: randomUUID(),
    role: uploaderRole,
    worker_login: e2eLogin,
    iat: tokenIssuedAt,
    exp: tokenIssuedAt + 3600,
  });
  const projectRoot = new URL("../../", import.meta.url).pathname;
  const workdir = mkdtempSync(join(tmpdir(), "ainigma-week4-artifact-e2e-"));
  try {
    const bundledContract = readFileSync(
      join(projectRoot, "crates/ainigma-artifact-builder/contract/software_hardware_security.toml"),
      "utf8",
    );
    const testContract = bundledContract.replace(
      'course_definition_key = "software-hardware-security"',
      'course_definition_key = "test-course-a"',
    );
    assert.notEqual(testContract, bundledContract, "test contract must change only the course key");
    const contractPath = join(workdir, "test-course-contract.toml");
    writeFileSync(contractPath, testContract, { mode: 0o600 });

    const workerEnv = {
      ...process.env,
      AINIGMA_ARTIFACT_BUILDER_ONCE: "1",
      AINIGMA_COURSE_CONTRACT: contractPath,
      AINIGMA_PROJECT_ROOT: projectRoot,
      DATABASE_URL: workerDatabaseUrl.toString(),
      PEPPER_KEY_ID: week4.pepper_id,
      FLAG_SALT: randomBytes(32).toString("hex"),
      WORKDIR: workdir,
      SUPABASE_URL: storageProxy.origin,
      SUPABASE_PUBLISHABLE_KEY: apiKey,
      AINIGMA_ARTIFACT_STORAGE_TOKEN: artifactWorkerToken,
    };
    for (const task of ["task1", "task2"]) {
      await execFileAsync(
        "nix",
        [
          "develop",
          "-c",
          "cargo",
          "run",
          "-p",
          "ainigma-artifact-builder",
          "--example",
          "software_hardware_security",
        ],
        {
          cwd: projectRoot,
          timeout: 10 * 60 * 1000,
          maxBuffer: 4 * 1024 * 1024,
          env: workerEnv,
        },
      );
      const [workspace] = await learnerRpc("get_my_assignment_workspace_status", {
        p_assignment_id: week4[`${task}_assignment_id`],
      });
      assert.equal(
        workspace.workspace_state,
        "ready",
        `${task} did not become ready after the host-run Rust worker`,
      );
    }

    async function learnerDownloads(assignmentId) {
      const outputs = await learnerRpc("get_my_assignment_outputs", {
        p_assignment_id: assignmentId,
      });
      const downloaded = new Map();
      for (const output of outputs) {
        assert.equal(output.output_kind, "download");
        const [download] = await learnerRpc("get_my_assignment_download", {
          p_assignment_id: assignmentId,
          p_output_id: output.output_id,
        });
        assert.equal(download.output_id, output.output_id);
        const response = await fetch(
          `${origin}/object/assignment-downloads/${download.object_ref}`,
          {
            headers: authHeaders(apiKey, learnerToken),
          },
        );
        assert(
          response.ok,
          `learner download failed for ${output.download_name}: ${response.status}`,
        );
        const contents = Buffer.from(await response.arrayBuffer());
        assert.equal(createHash("sha256").update(contents).digest("hex"), download.object_digest);
        assert.equal(contents.length, Number(download.size_bytes));
        downloaded.set(output.download_name, contents);
      }
      return downloaded;
    }

    async function submitAnswer(assignmentId, subpartKey, answer) {
      const [submission] = await learnerRpc("submit_assignment_answer", {
        p_assignment_id: assignmentId,
        p_answer: answer,
        p_idempotency_key: randomUUID(),
        p_subpart_key: subpartKey,
      });
      assert(submission, "submission RPC returned no grading result");
      return submission;
    }

    const task1Downloads = await learnerDownloads(week4.task1_assignment_id);
    assert.equal(task1Downloads.size, 2);
    assert(task1Downloads.has("encrypted_output.txt"));
    assert(task1Downloads.has("reversable.bin"));
    const binary = task1Downloads.get("reversable.bin");
    assert(binary.subarray(0, 4).equals(Buffer.from([0x7f, 0x45, 0x4c, 0x46])));
    assert.equal(binary[4], 2, "generated challenge must be ELF64");
    assert.equal(binary[5], 1, "generated challenge must be little-endian ELF");
    assert.equal(binary.readUInt16LE(18), 62, "generated challenge must target x86_64");
    const flag = solveWeek4(binary, task1Downloads.get("encrypted_output.txt"));
    assert.equal(
      (await submitAnswer(week4.task1_assignment_id, "answer", "wrong-answer")).verdict,
      "incorrect",
    );
    const task1Submission = await submitAnswer(week4.task1_assignment_id, "answer", flag);
    assert.equal(task1Submission.verdict, "correct");
    assert.equal(Number(task1Submission.points_awarded_numerator), 1);
    console.log(
      "PASS: Task 1 request → host Rust worker → private Storage → ELF solve → wrong/correct grading",
    );

    const task2Downloads = await learnerDownloads(week4.task2_assignment_id);
    assert.deepEqual([...task2Downloads.keys()], ["task2-documents.zip"]);
    const task2Path = join(workdir, "student-task2-documents.zip");
    writeFileSync(task2Path, task2Downloads.get("task2-documents.zip"), { mode: 0o600 });
    const task2Answers = JSON.parse(
      run(
        "nix",
        ["develop", "-c", "python3", "supabase/tests/solve_task2_documents.py", task2Path],
        "",
        {
          cwd: projectRoot,
          timeout: 2 * 60 * 1000,
          env: { ...process.env, PYTHONDONTWRITEBYTECODE: "1" },
        },
      ),
    );
    const expectedKeys = [
      "malicious_pdf",
      "pdf_auto_execution_key",
      "pdf_action_type",
      "pdf_decoded_message",
      "pdf_javascript_method",
      "pdf_target",
      "malicious_doc",
      "macro_entrypoint",
      "interpreter",
      "powershell_option",
      "written_filename",
      "executed_program",
    ];
    assert.deepEqual(Object.keys(task2Answers), expectedKeys);
    for (const [index, subpartKey] of expectedKeys.entries()) {
      const submission = await submitAnswer(
        week4.task2_assignment_id,
        subpartKey,
        task2Answers[subpartKey],
      );
      assert.equal(submission.verdict, "correct", `${subpartKey} did not grade correct`);
      console.log(`PASS: Task 2 subpart ${index + 1}/${expectedKeys.length} graded correct`);
    }
    const [progress] = await learnerRpc("get_my_assignment_progress", {
      p_course_route_key: "test-course-a-test-course-a-local",
      p_assignment_key: "week4-malware-task-2",
    });
    assert.equal(progress.required_subparts_completed, expectedKeys.length);
    assert.equal(progress.required_subparts_total, expectedKeys.length);
    assert.equal(progress.earned_points_total_numerator, "1");
    assert.equal(progress.earned_points_total_denominator, "1");
    console.log(
      "PASS: Task 2 request → host Rust worker → private Storage → static analysis → all answers graded correct",
    );
  } finally {
    rmSync(workdir, { recursive: true, force: true });
  }
} finally {
  if (storageProxy) {
    await new Promise((resolve) => storageProxy.server.close(resolve));
  }
  if (restContainerCreated) {
    spawnSync("docker", ["rm", "-f", restContainer], { stdio: "ignore" });
  }
  if (containerCreated) {
    spawnSync("docker", ["rm", "-f", storageContainer], { stdio: "ignore" });
  }
  if (volumeCreated) {
    spawnSync("docker", ["volume", "rm", storageVolume], { stdio: "ignore" });
  }
  if (databaseCreated) {
    try {
      psql(`drop database ${database} with (force);`, "postgres", "supabase_admin");
    } catch {
      // Preserve the original failure; the unique disposable DB is safe to
      // remove manually if Docker/Postgres itself became unavailable.
    }
  }
  if (e2eLoginCreated) {
    try {
      psql(
        `revoke ainigma_artifact_builder from ${e2eLogin};
          drop role if exists ${e2eLogin};`,
        "postgres",
        "supabase_admin",
      );
    } catch {
      // This login exists only to exercise the worker against the disposable DB.
    }
  }
  if (!uploaderRoleExisted) {
    try {
      psql(`drop role if exists ${uploaderRole};`, "postgres", "supabase_admin");
    } catch {
      // Same cleanup rule as the disposable database above.
    }
  }
}
