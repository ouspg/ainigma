// Run manually: vp run supabase:test:storage
//
// Clones the current local database, verifies its private Storage contract,
// starts a temporary Storage API against that clone, and removes every
// database/container/volume it created. The development database and its
// object volume are never written.
import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes, randomUUID } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

const databaseContainer =
  process.env.SUPABASE_DB_CONTAINER || "supabase_db_supabase";
const sourceStorageContainer =
  process.env.SUPABASE_STORAGE_CONTAINER || "supabase_storage_supabase";
const suffix = `${process.pid}_${randomUUID().replaceAll("-", "").slice(0, 8)}`;
const database = `ainigma_assignment_storage_${suffix}`;
const storageContainer = `ainigma-storage-test-${suffix}`;
const storageVolume = `ainigma_storage_test_${suffix}`;
const uploaderRole = "ainigma_artifact_storage_uploader";
const e2eLogin = `ainigma_week4_${suffix}`;
let databaseCreated = false;
let containerCreated = false;
let volumeCreated = false;
let uploaderRoleExisted = false;
let e2eLoginCreated = false;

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
  const authContext = sqlFile("./fixtures/auth_context.inc");
  const identities = sqlFile("./fixtures/seed_identities.inc").replace(
    "\\ir auth_context.inc",
    authContext,
  );
  return sqlFile(path).replace("\\ir fixtures/seed_identities.inc", identities);
}

function base64url(value) {
  return Buffer.from(value).toString("base64url");
}

function signJwt(secret, claims) {
  const header = base64url(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const payload = base64url(JSON.stringify(claims));
  const signature = createHmac("sha256", secret)
    .update(`${header}.${payload}`)
    .digest("base64url");
  return `${header}.${payload}.${signature}`;
}

function learnerSql(authUserId, query) {
  assert.match(
    authUserId,
    /^[0-9a-f-]{36}$/i,
    "learner Auth ID must be a UUID",
  );
  return `begin;
    set local role authenticated;
    set local request.jwt.claim.sub = '${authUserId}';
    set local request.jwt.claims = '{"sub":"${authUserId}","role":"authenticated"}';
    ${query}
    commit;`;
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
  throw new Error(
    "could not recover the generated flag from the downloaded ELF and ciphertext",
  );
}

function decodeClaims(token) {
  return JSON.parse(
    Buffer.from(token.split(".")[1], "base64url").toString("utf8"),
  );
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
    `grant connect on database ${database} to postgres, supabase_storage_admin;`,
    "postgres",
    "supabase_admin",
  );
  psql(
    readFileSync(new URL("../roles.sql", import.meta.url), "utf8"),
    database,
    "supabase_admin",
  );
  // The clone installs the Vault extension fresh, which re-creates the platform's
  // grants to service_role. Vault is owned by supabase_admin, so only that owner
  // can narrow them; mirror the owner-applied step a deployment runs.
  psql(
    readFileSync(new URL("../vault_access.sql", import.meta.url), "utf8"),
    database,
    "supabase_admin",
  );

  const storageSchemaPresent =
    psql(
      "select to_regprocedure('private.can_upload_assignment_download_object(text,text)') is not null;",
    ).trim() === "t";
  assert(
    storageSchemaPresent,
    "current schema must contain the private Storage upload contract",
  );

  const lookupIndexPresent =
    psql(
      "select to_regclass('private.assignment_generation_outputs_download_object_ref_key') is not null;",
    ).trim() === "t";
  assert(
    lookupIndexPresent,
    "current schema must contain the download object lookup index",
  );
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
  assert(
    !setupOutput.includes("not ok"),
    `Storage setup failed:\n${setupOutput}`,
  );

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

  const sourceStorage = JSON.parse(
    docker(["inspect", sourceStorageContainer]),
  )[0];
  const environment = new Map(
    sourceStorage.Config.Env.map((entry) => {
      const split = entry.indexOf("=");
      return [entry.slice(0, split), entry.slice(split + 1)];
    }),
  );
  const jwtSecret = environment.get("AUTH_JWT_SECRET");
  const apiKey = environment.get("ANON_KEY");
  const sourceDatabaseUrl = environment.get("DATABASE_URL");
  assert(
    jwtSecret && apiKey && sourceDatabaseUrl,
    "Storage container credentials are incomplete",
  );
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
  for (const [name, value] of environment)
    runArgs.push("-e", `${name}=${value}`);
  runArgs.push(sourceStorage.Config.Image);
  docker(runArgs);
  containerCreated = true;
  const published = docker(["port", storageContainer, "5000/tcp"]).trim();
  const port = published.slice(published.lastIndexOf(":") + 1);
  assert.match(port, /^\d+$/);
  const origin = `http://127.0.0.1:${port}`;
  await waitForStorage(origin);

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
  assert(
    response.ok,
    `scoped upload failed: ${response.status} ${await response.text()}`,
  );
  response = await upload();
  const duplicateBody = await response.text();
  assert(
    [400, 409].includes(response.status) &&
      /duplicate|exists/i.test(duplicateBody),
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
  assert(
    response.ok,
    "the lease holder must be able to stage another generation object",
  );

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
  assert(
    !response.ok,
    "worker upload authority must end with build completion",
  );
  response = await fetch(objectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(
    !response.ok,
    "combined download must remain hidden until its instance is ready",
  );
  response = await signObject(ownerToken);
  assert(
    !response.ok,
    "learner must not sign a combined download before instance readiness",
  );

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
    throw new Error(
      `intended learner signing failed: ${response.status} ${await response.text()}`,
    );
  }
  const signed = await response.json();
  assert.equal(
    typeof signed.signedURL,
    "string",
    "Storage must return a signed object URL",
  );
  response = await fetch(new URL(signed.signedURL, origin));
  assert(response.ok, `signed learner download failed: ${response.status}`);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), body);
  response = await signObject(otherToken);
  assert(!response.ok, "another learner must not sign the object");
  response = await fetch(unregisteredObjectUrl, {
    headers: authHeaders(apiKey, ownerToken),
  });
  assert(
    !response.ok,
    "an unregistered object must remain private after generation readiness",
  );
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
  assert.deepEqual(
    await response.json(),
    [],
    "learner must not list bucket contents",
  );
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
  const fixture = testFixture(
    "./fixtures/week4_artifact_builder_e2e.sql",
  ).replaceAll("ainigma_week4_e2e", e2eLogin);
  const fixtureOutput = psql(fixture).trim().split(/\r?\n/).at(-1);
  const week4 = JSON.parse(fixtureOutput);
  assert.match(week4.assignment_id, /^[0-9a-f-]{36}$/i);
  assert.match(week4.generation_id, /^[0-9a-f-]{36}$/i);
  assert.equal(
    psql(`select count(*) from private.assignment_generation_operations
      where generation_id='${week4.generation_id}' and operation_kind='build_assignment_artifact'
        and status='queued';`).trim(),
    "1",
    "Week 4 fixture must enqueue exactly one artifact build",
  );
  assert.equal(
    psql(
      learnerSql(
        week4.owner_auth_id,
        `select workspace_state::text
        from public.get_my_assignment_workspace_status('${week4.assignment_id}'::uuid);`,
      ),
    ).trim(),
    "building",
    "authenticated learner RPC must show the queued artifact generation",
  );
  console.log(
    "PASS: Week 4 assignment fixture publishes and queues one artifact build",
  );

  if (process.platform !== "linux" || process.arch !== "x64") {
    console.log(
      `SKIP: native malware artifact E2E requires an x86_64 Linux host; current host is ${process.platform}/${process.arch}`,
    );
  } else {
    const databasePortMapping = docker([
      "port",
      databaseContainer,
      "5432/tcp",
    ]).trim();
    const databasePort = databasePortMapping.match(/:(\d+)$/)?.[1];
    assert(
      databasePort,
      `cannot determine host port for ${databaseContainer}: ${databasePortMapping}`,
    );
    const workerDatabaseUrl = new URL(sourceDatabaseUrl);
    workerDatabaseUrl.hostname = "127.0.0.1";
    workerDatabaseUrl.port = databasePort;
    workerDatabaseUrl.username = e2eLogin;
    workerDatabaseUrl.password = e2ePassword;
    workerDatabaseUrl.pathname = `/${database}`;

    const tokenIssuedAt = Math.floor(Date.now() / 1000);
    const workerToken = signJwt(jwtSecret, {
      iss: baseClaims.iss || "supabase",
      aud: "authenticated",
      sub: randomUUID(),
      role: uploaderRole,
      worker_login: e2eLogin,
      iat: tokenIssuedAt,
      exp: tokenIssuedAt + 3600,
    });
    const workdir = mkdtempSync(join(tmpdir(), "ainigma-week4-artifact-e2e-"));
    try {
      const workerResult = run(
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
        "",
        {
          cwd: new URL("../../", import.meta.url).pathname,
          timeout: 60 * 60 * 1000,
          env: {
            ...process.env,
            AINIGMA_ARTIFACT_BUILDER_ONCE: "1",
            DATABASE_URL: workerDatabaseUrl.toString(),
            PEPPER_KEY_ID: week4.pepper_id,
            FLAG_SALT: randomBytes(32).toString("hex"),
            WORKDIR: workdir,
            SUPABASE_URL: origin,
            SUPABASE_PUBLISHABLE_KEY: apiKey,
            AINIGMA_ARTIFACT_STORAGE_TOKEN: workerToken,
          },
        },
      );
      assert.equal(
        workerResult.status,
        0,
        `artifact worker failed:\n${workerResult.stderr}\n${workerResult.stdout}`,
      );

      const assignmentId = week4.assignment_id;
      const authId = week4.owner_auth_id;
      const week4LearnerToken = signJwt(jwtSecret, {
        iss: baseClaims.iss || "supabase",
        aud: "authenticated",
        sub: authId,
        role: "authenticated",
        iat: Math.floor(Date.now() / 1000),
        exp: Math.floor(Date.now() / 1000) + 600,
      });
      const outputs = JSON.parse(
        psql(
          learnerSql(
            authId,
            `select coalesce(json_agg(json_build_object(
              'generation_id', output.generation_id,
              'output_id', output.output_id,
              'output_key', output.output_key,
              'download_name', output.download_name,
              'object_ref', download.object_ref,
              'object_digest', download.object_digest,
              'size_bytes', download.size_bytes
            ) order by output.output_key), '[]'::json)::text
            from public.get_my_assignment_outputs('${assignmentId}'::uuid) as output
            cross join lateral public.get_my_assignment_download(
              '${assignmentId}'::uuid, output.output_id
            ) as download
            where output.output_kind = 'download';`,
          ),
        ),
      );
      assert.deepEqual(outputs.map((output) => output.download_name).sort(), [
        "encrypted_output.txt",
        "reversable.bin",
      ]);
      assert.deepEqual(outputs.map((output) => output.output_key).sort(), [
        "binary",
        "encrypted-output",
      ]);

      const downloaded = new Map();
      for (const output of outputs) {
        const downloadResponse = await fetch(
          `${origin}/object/assignment-downloads/${output.object_ref}`,
          { headers: authHeaders(apiKey, week4LearnerToken) },
        );
        assert(
          downloadResponse.ok,
          `learner download failed for ${output.download_name}: ${downloadResponse.status}`,
        );
        const contents = Buffer.from(await downloadResponse.arrayBuffer());
        assert.equal(
          createHash("sha256").update(contents).digest("hex"),
          output.object_digest,
        );
        assert.equal(contents.length, Number(output.size_bytes));
        downloaded.set(output.download_name, contents);
      }
      const binary = downloaded.get("reversable.bin");
      assert(
        binary.subarray(0, 4).equals(Buffer.from([0x7f, 0x45, 0x4c, 0x46])),
      );
      assert.equal(binary[4], 2, "generated challenge must be ELF64");
      assert.equal(
        binary[5],
        1,
        "generated challenge must be little-endian ELF",
      );
      assert.equal(
        binary.readUInt16LE(18),
        62,
        "generated challenge must target x86_64",
      );
      const flag = solveWeek4(binary, downloaded.get("encrypted_output.txt"));
      const submission = JSON.parse(
        psql(
          learnerSql(
            authId,
            `select row_to_json(result)::text
            from public.submit_assignment_answer(
              '${assignmentId}'::uuid, '${flag}', '${randomUUID()}', 'answer'
            ) as result;`,
          ),
        ),
      );
      assert.equal(
        submission.verdict,
        "correct",
        "answer recovered from learner downloads must grade correct",
      );
      assert.equal(Number(submission.points_awarded_numerator), 1);
      console.log(
        "PASS: queued Week 4 generation → native ELF + ciphertext → Storage upload → learner download → solve → correct grade",
      );
    } finally {
      rmSync(workdir, { recursive: true, force: true });
    }
  }
} finally {
  if (containerCreated) {
    spawnSync("docker", ["rm", "-f", storageContainer], { stdio: "ignore" });
  }
  if (volumeCreated) {
    spawnSync("docker", ["volume", "rm", storageVolume], { stdio: "ignore" });
  }
  if (databaseCreated) {
    try {
      psql(
        `drop database ${database} with (force);`,
        "postgres",
        "supabase_admin",
      );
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
      psql(
        `drop role if exists ${uploaderRole};`,
        "postgres",
        "supabase_admin",
      );
    } catch {
      // Same cleanup rule as the disposable database above.
    }
  }
}
