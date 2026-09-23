// Run manually after applying the local declarative schema migration:
//
//   vp exec node crates/ainigma-sandbox-worker/scripts/e2e_database_worker.mjs
//
// This is intentionally outside `supabase/tests/`: it boots real SmolVMs and
// needs the host virtualization entitlement. It clones the local Supabase
// database into a disposable database, creates a dedicated restricted LOGIN,
// and drops both the clone and LOGIN afterwards. It does not reset or modify
// development application data.

import assert from "node:assert/strict";
import { randomUUID, createHash } from "node:crypto";
import { appendFileSync, existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, resolve } from "node:path";
import { spawn, spawnSync } from "node:child_process";
import net from "node:net";
import { fileURLToPath } from "node:url";

const scriptDirectory = dirname(fileURLToPath(import.meta.url));
const root = resolve(scriptDirectory, "../../..");
const container = process.env.SUPABASE_DB_CONTAINER || "supabase_db_supabase";
const databaseHost = process.env.SUPABASE_DB_HOST || "127.0.0.1";
const databasePort = process.env.SUPABASE_DB_PORT || "54322";
const databasePassword = process.env.SUPABASE_DB_PASSWORD || "postgres";
const database = `ainigma_instance_worker_e2e_${process.pid}`;
const workerLogin = `ainigma_vm_e2e_${process.pid}`;
const password = randomUUID();
const run = `${process.pid}_${Date.now()}`;
const assignmentKey = `e2e-vm-${run}`;
const workerHostId = randomUUID();
const builderHostId = randomUUID();
const builderProcessGeneration = randomUUID();
const image = resolve(root, "crates/ainigma-sandbox-worker/demo-image.tar");
const migration = resolve(
  root,
  "supabase/migrations/20260916154037_instance_worker_notifications_and_recovery.sql",
);
const imageDigest = createHash("sha256").update(readFileSync(image)).digest("hex");
const artifactRef = `file://${image}`;
// Only Ainigma's manifest/bindings live here. SmolVM retains its normal host
// cache and version-matched templates, while the unique VM is destroyed by
// the cleanup event before this directory is removed.
const stateDirectory = mkdtempSync(resolve(tmpdir(), "ainigma-sandbox-worker-e2e-"));
const binary = resolve(root, "target/debug/ainigma-sandbox-worker");
const agentRootfs =
  process.env.SMOLVM_AGENT_ROOTFS ||
  resolve(homedir(), "Library/Application Support/smolvm/agent-rootfs");
const libDir = process.env.SMOLVM_LIB_DIR || resolve(root, "vendor/smolvm/lib");

if (!existsSync(binary)) {
  throw new Error(
    `Build the worker first: cargo build -p ainigma-sandbox-worker (${binary} is missing)`,
  );
}
if (!existsSync(image)) {
  throw new Error(`The real-VM fixture is missing: ${image}`);
}
if (!existsSync(migration)) {
  throw new Error(`The worker-notification migration is missing: ${migration}`);
}
if (!agentRootfs || !existsSync(agentRootfs)) {
  throw new Error(
    "Install SmolVM agent rootfs or set SMOLVM_AGENT_ROOTFS before running this real-VM harness",
  );
}
if (!existsSync(libDir)) {
  throw new Error(`SmolVM runtime library directory is missing: ${libDir}`);
}
const dockerArgs = (...args) => ["exec", "-i", "-e", `PGPASSWORD=${password}`, container, ...args];

function runDocker(args, input = "") {
  const result = spawnSync("docker", dockerArgs(...args), {
    input,
    encoding: "utf8",
    maxBuffer: 128 * 1024 * 1024,
  });
  if (result.status !== 0) {
    throw new Error(result.stderr || `docker ${args.join(" ")} failed`);
  }
  return result.stdout;
}

function sql(query, db = database, user = "postgres") {
  const passwordForUser = user === workerLogin ? password : databasePassword;
  const result = spawnSync(
    "psql",
    [
      "-h",
      databaseHost,
      "-p",
      databasePort,
      "-X",
      "-qAt",
      "-U",
      user,
      "-d",
      db,
      "-v",
      "ON_ERROR_STOP=1",
    ],
    {
      input: query,
      encoding: "utf8",
      maxBuffer: 128 * 1024 * 1024,
      env: { ...process.env, PGPASSWORD: passwordForUser },
    },
  );
  if (result.status !== 0) {
    throw new Error(result.stderr || `psql as ${user} against ${db} failed`);
  }
  return result.stdout;
}

function queryJson(query) {
  const output = sql(query).trim();
  return output ? JSON.parse(output) : null;
}

async function waitFor(read, description, timeoutMs = 180_000, timeoutContext = () => "") {
  const deadline = Date.now() + timeoutMs;
  let lastError;
  while (Date.now() < deadline) {
    try {
      const value = await read();
      if (value) return value;
    } catch (error) {
      if (error?.fatal) throw error;
      lastError = error;
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  const context = timeoutContext();
  throw new Error(
    `${description} timed out${lastError ? `: ${lastError.message}` : ""}` +
      `${context ? `\n${context}` : ""}`,
  );
}

function echo(port, payload) {
  return new Promise((resolvePromise, reject) => {
    const socket = net.createConnection({ host: "127.0.0.1", port });
    const received = [];
    socket.setTimeout(10_000);
    socket.once("connect", () => socket.write(payload));
    socket.on("data", (data) => {
      received.push(data);
      const all = Buffer.concat(received);
      if (all.length >= payload.length) {
        socket.end();
        resolvePromise(all.subarray(0, payload.length));
      }
    });
    socket.once("timeout", () => {
      socket.destroy();
      reject(new Error("echo socket timed out"));
    });
    socket.once("error", reject);
  });
}

function connectionFails(port) {
  return new Promise((resolvePromise) => {
    const socket = net.createConnection({ host: "127.0.0.1", port });
    socket.setTimeout(2_000);
    socket.once("connect", () => {
      socket.destroy();
      resolvePromise(false);
    });
    socket.once("error", () => resolvePromise(true));
    socket.once("timeout", () => {
      socket.destroy();
      resolvePromise(true);
    });
  });
}

function launchedTestVmNames() {
  try {
    const contents = JSON.parse(readFileSync(resolve(stateDirectory, "bindings.json"), "utf8"));
    return Object.values(contents.bindings)
      .filter((binding) => binding.launch_intent)
      .map((binding) => binding.local_instance_id);
  } catch {
    return [];
  }
}

function stopLaunchedTestVm(name) {
  // Service shutdown deliberately preserves VMs for a replacement worker.
  // This disposable harness instead owns a unique name and must stop it
  // before it removes the only test-local binding file on an error path.
  const result = spawnSync(
    process.env.SMOLVM_BIN || "smolvm",
    ["machine", "stop", "--name", name],
    { encoding: "utf8" },
  );
  if (result.status === 0) return true;
  console.error(
    `warning: could not stop disposable test VM ${name}: ${result.stderr || result.error || "unknown error"}`,
  );
  return false;
}

let databaseCreated = false;
let loginCreated = false;
let worker;
let workerOutput = "";
let workerExit;

function recordWorkerOutput(data) {
  const text = data.toString();
  workerOutput += text;
  appendFileSync(resolve(stateDirectory, "worker.log"), text);
}

try {
  assert.equal(
    sql(`select count(*) from pg_database where datname = '${database}'`, "postgres"),
    "0\n",
  );
  sql(`create database ${database};`, "postgres", "supabase_admin");
  databaseCreated = true;
  const dump = runDocker([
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
  sql(dump, database, "supabase_admin");
  // The development DB intentionally stays untouched. Apply the generated
  // forward migration only to this clone, so the test proves the migration
  // as well as the worker code it requires.
  sql(readFileSync(migration, "utf8"), database, "supabase_admin");

  sql(
    `create role ${workerLogin} login password '${password}';
     grant ainigma_instance_worker to ${workerLogin};`,
    "postgres",
    "supabase_admin",
  );
  loginCreated = true;
  sql(`
    select private.register_worker_host(
      '${workerHostId}', '${workerLogin}', 'instance_worker', 'e2e-${run}',
      (select id from public.courses where offering_key = 'test-course-a-local')
    );
    select private.register_worker_assignment_support(
      '${workerHostId}', 'instance', '1.0.0'
    );
  `);

  worker = spawn(binary, [], {
    cwd: root,
    env: {
      ...process.env,
      AINIGMA_SANDBOX_WORKER_DATABASE_URL: `postgresql://${workerLogin}:${password}@127.0.0.1:54322/${database}?sslmode=disable`,
      AINIGMA_SANDBOX_ARTIFACT_ROOT: dirname(image),
      AINIGMA_SANDBOX_INGRESS_HOST: "tasks.e2e.test",
      AINIGMA_SANDBOX_INGRESS_PORT: "31337",
      // This local host's signed libkrun bundle has a known-good 10/10 GiB
      // template profile. It stays within the supervisor's default per-VM
      // storage cap; production retains the shellcoding 2/2 GiB defaults.
      AINIGMA_SANDBOX_STORAGE_GIB: "10",
      AINIGMA_SANDBOX_OVERLAY_GIB: "10",
      AINIGMA_SANDBOX_WORKER_BINDINGS_PATH: resolve(stateDirectory, "bindings.json"),
      // The installed agent rootfs and normal SmolVM cache are trusted host
      // prerequisites. Ainigma's own state is isolated by the bindings path.
      SMOLVM_AGENT_ROOTFS: agentRootfs,
      // Cargo development binaries are not a packaged SmolVM distribution;
      // point the boot subprocess at this repository's bundled libkrun.
      SMOLVM_LIB_DIR: libDir,
      RUST_LOG: "debug",
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  worker.stdout.on("data", recordWorkerOutput);
  worker.stderr.on("data", recordWorkerOutput);
  worker.on("exit", (code, signal) => {
    workerExit = { code, signal };
  });

  await waitFor(
    () => workerOutput.includes("database sandbox worker is listening"),
    "worker PostgreSQL LISTEN startup",
    30_000,
  );

  // Fake the artifact-builder output, but preserve the real committed
  // artifact -> provision event chain. The sandbox worker never builds it.
  sql(`
    begin;
    select set_config('e2e.pepper', private.register_assignment_verifier_pepper(
      vault.create_secret('e2e-pepper-${run}', null, 'sandbox worker e2e', null)
    )::text, true);
    set local role ainigma_publisher;
    select set_config('e2e.version', private.register_assignment_version(
      private.register_assignment_definition('test-course-a', '${assignmentKey}'),
      '1.0.0', 'instance'
    )::text, true);
    select private.register_assignment_version_subpart(
      current_setting('e2e.version')::uuid, 'answer', 'learner_answer', 1,
      true, 'trim-v1', 'generated', 128
    );
    select private.publish_course_release_assignments(
      '60000000-0000-0000-0000-000000000001',
      jsonb_build_array(jsonb_build_object(
        'assignment_key', '${assignmentKey}', 'assignment_version', '1.0.0'
      ))
    );
    select private.publish_course_offering_assignments(
      'test-course-a-test-course-a-local',
      jsonb_build_array(jsonb_build_object(
        'assignment_key', '${assignmentKey}',
        'group_key', 'e2e-${run}',
        'submission_deadline', '2099-01-01T00:00:00Z'
      ))
    );
    reset role;
    select set_config('e2e.assignment', (
      select id::text from private.assignments where assignment_key = '${assignmentKey}'
    ), true);
    select set_config('request.jwt.claim.sub',
      '50000000-0000-0000-0000-000000000002', true);
    set local role authenticated;
    select set_config('e2e.generation', (
      select generation_id::text from public.request_assignment_generation(
        current_setting('e2e.assignment')::uuid, '1.0.0', 'e2e-${run}'
      )
    ), true);
    reset role;
    insert into private.worker_hosts (
      worker_host_id, database_login_role, worker_kind, host_label
    ) values ('${builderHostId}', 'postgres', 'artifact_builder', 'e2e-builder-${run}');
    select private.register_worker_assignment_support('${builderHostId}', 'instance', '1.0.0');
    set local role ainigma_artifact_builder;
    select private.start_worker_process('${builderProcessGeneration}');
    select set_config('e2e.build_op', operation_id::text, true),
      set_config('e2e.build_token', claim->>'lease_token', true)
    from private.claim_next_assignment_work(
      '${builderProcessGeneration}', 'build_assignment_artifact'
    );
    select private.register_generated_assignment_verifier(
      current_setting('e2e.build_op')::uuid,
      current_setting('e2e.build_token')::uuid,
      'answer', 'e2e-answer', current_setting('e2e.pepper')::uuid
    );
    select private.complete_assignment_artifact_build(
      current_setting('e2e.build_op')::uuid,
      current_setting('e2e.build_token')::uuid,
      '${artifactRef}', '${imageDigest}'
    );
    reset role;
    commit;
  `);

  // End-to-end test 1: the listener receives the provision wake-up, the
  // worker launches a real microVM, verifies its guest service, and commits
  // only the public ingress descriptor (never its loopback forward).
  const ready = await waitFor(
    () => {
      if (workerOutput.includes("VM start failed")) {
        const error = new Error(`worker rejected the real VM launch:\n${workerOutput}`);
        error.fatal = true;
        throw error;
      }
      const instance = queryJson(`
      select row_to_json(instance)
      from private.assignment_instances as instance
      join private.assignments as assignment on assignment.id = instance.assignment_id
      where assignment.assignment_key = '${assignmentKey}'
    `);
      return instance?.state === "ready" ? instance : null;
    },
    "real VM readiness",
    180_000,
    () =>
      [
        `worker exit: ${workerExit ? JSON.stringify(workerExit) : "still running"}`,
        `worker output:\n${workerOutput || "(none)"}`,
      ].join("\n"),
  );
  assert.equal(ready.provider_instance_ref, `smolvm:${ready.instance_id}`);
  assert.equal(ready.connection_protocol, "tcp");
  assert.equal(ready.connection_host, "tasks.e2e.test");
  assert.equal(ready.connection_port, 31337);
  const binding = await waitFor(() => {
    const contents = JSON.parse(readFileSync(resolve(stateDirectory, "bindings.json"), "utf8"));
    return Object.values(contents.bindings).find(
      (item) => item.instance_id === ready.instance_id && item.local_host_port,
    );
  }, "worker-private loopback binding");
  const payload = Buffer.from("e2e real VM echo\n");
  assert.deepEqual(await echo(binding.local_host_port, payload), payload);
  console.log("PASS: LISTEN -> provision -> real VM -> committed public ingress descriptor + echo");

  // End-to-end test 2: an authenticated stop event wakes the same listener;
  // the worker strongly destroys the real VM and atomically completes cleanup.
  sql(`
    begin;
    select set_config('request.jwt.claim.sub',
      '50000000-0000-0000-0000-000000000002', true);
    set local role authenticated;
    select public.request_assignment_instance_stop('${ready.instance_id}', 'e2e-cleanup-${run}');
    commit;
  `);
  const stopped = await waitFor(
    () => {
      const instance = queryJson(`
      select row_to_json(instance)
      from private.assignment_instances as instance
      where instance.instance_id = '${ready.instance_id}'
    `);
      return instance?.state === "stopped" ? instance : null;
    },
    "real VM cleanup",
    180_000,
    () =>
      [
        `worker exit: ${workerExit ? JSON.stringify(workerExit) : "still running"}`,
        `worker output:\n${workerOutput || "(none)"}`,
      ].join("\n"),
  );
  assert.equal(stopped.state, "stopped");
  assert.equal(await connectionFails(binding.local_host_port), true);
  assert.equal(
    sql(`select count(*) from private.assignment_instance_control_operations
         where instance_id='${ready.instance_id}' and status='completed'`).trim(),
    "1",
  );
  assert.ok(
    (workerOutput.match(/assignment work wake-up received/g) || []).length >= 2,
    "the worker must receive separate provision and cleanup PostgreSQL wake-ups",
  );
  console.log("PASS: LISTEN -> cleanup event -> real VM stopped -> cleanup archived");
} finally {
  const launchedVmNames = launchedTestVmNames();
  if (worker?.exitCode === null) {
    worker.kill("SIGINT");
    await Promise.race([
      new Promise((resolvePromise) => worker.once("exit", resolvePromise)),
      new Promise((resolvePromise) => setTimeout(resolvePromise, 10_000)),
    ]);
    if (worker.exitCode === null) worker.kill("SIGKILL");
  }
  const testVmTeardownFailed = launchedVmNames.some((name) => !stopLaunchedTestVm(name));
  if (databaseCreated) {
    try {
      sql(`drop database ${database} with (force);`, "postgres", "supabase_admin");
    } catch (error) {
      console.error(`warning: could not drop disposable database ${database}: ${error.message}`);
    }
  }
  if (loginCreated) {
    try {
      sql(`drop role ${workerLogin};`, "postgres", "supabase_admin");
    } catch (error) {
      console.error(`warning: could not drop disposable login ${workerLogin}: ${error.message}`);
    }
  }
  if (testVmTeardownFailed) {
    console.error(`preserving test-local VM bindings for manual recovery: ${stateDirectory}`);
  } else {
    rmSync(stateDirectory, { recursive: true, force: true });
  }
}
