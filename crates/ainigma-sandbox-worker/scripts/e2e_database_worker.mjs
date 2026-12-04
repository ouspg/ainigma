// Real-VM test of the SmolVM sandbox worker against the database contract.
//
// Run inside `nix develop`, with the local Supabase running, after building
// the workers and the demo image:
//
//   cargo build -p ainigma-sandbox-worker --features smolvm
//   cargo build -p ainigma-ingress-worker
//   (cd crates/ainigma-sandbox-worker && demo/build.sh)
//   vp exec node crates/ainigma-sandbox-worker/scripts/e2e_database_worker.mjs
//
// Everything is disposable: a clone of the local database, restricted worker
// and ingress LOGINs, and a private SmolVM engine data directory, all removed
// afterwards. The worker's `smolmachines` SDK supplies the engine of its own
// version. A batch of participants receive real microVMs, and one reaches its lab
// as a participant would: through the ingress worker, with the ticket the database
// issued. Both workers run as this one account, so the ingress and worker UID
// checks pass by equality; their separation needs Linux. Then every way a lab ends is
// exercised against the database's lifecycle rules: capacity, participant stop
// (also while provisioning and straight after a restart), membership
// revocation, lab restart, worker crashes before and during a provision, a lab
// dying underneath the worker, and lifetime expiry. After
// every step the engine must run exactly the labs the database calls ready;
// at the end nothing may be left: no VM, no open operation, no queued
// delivery.

import assert from "node:assert/strict";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import {
  chmodSync,
  chownSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
} from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import net from "node:net";
import { tmpdir } from "node:os";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { cloneDatabase, psql, sqlWithIncludes } from "../../../supabase/tests/harness.mjs";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../../..");
const participantCount = 4;
// One lab fewer than participants, so the last one has to wait for capacity.
const capacity = participantCount - 1;
const image = resolve(root, "crates/ainigma-sandbox-worker/demo-image.tar");
const targetDir = process.env.CARGO_TARGET_DIR || resolve(root, "target");
const binary =
  process.env.AINIGMA_SANDBOX_WORKER_BIN || resolve(targetDir, "debug/ainigma-sandbox-worker");
const ingressBinary =
  process.env.AINIGMA_INGRESS_WORKER_BIN || resolve(targetDir, "debug/ainigma-ingress-worker");
for (const [path, hint] of [
  [binary, "cargo build -p ainigma-sandbox-worker --features smolvm"],
  [ingressBinary, "cargo build -p ainigma-ingress-worker"],
  [image, "cd crates/ainigma-sandbox-worker && demo/build.sh"],
]) {
  if (!existsSync(path)) throw new Error(`${path} is missing; run: ${hint}`);
}

const run = `${process.pid}_${Date.now()}`;
const database = `ainigma_vm_e2e_${process.pid}`;
const workerLogin = `ainigma_vm_e2e_${process.pid}`;
const ingressLogin = `ainigma_vm_e2e_ingress_${process.pid}`;
const password = randomUUID();
const workerHostId = randomUUID();
const ingressHostId = randomUUID();
const endpointId = randomUUID();
// Both services run as this account here; in deployment they are two users.
const uid = process.getuid();
const builderProcess = randomUUID();
const artifactRef = `file://${image}`;
const imageDigest = createHash("sha256").update(readFileSync(image)).digest("hex");
const scratch = mkdtempSync(resolve(tmpdir(), "ainigma-vm-e2e-"));
const engineData = resolve(scratch, "engine");
// The worker's challenge socket. macOS gives a new directory its parent's
// group, so the harness creates the directory with the worker's own group,
// the ownership the worker requires of it.
const socketDir = resolve(scratch, "s");
const socketPath = resolve(socketDir, "worker.sock");
mkdirSync(socketDir);
chmodSync(socketDir, 0o750);
chownSync(socketDir, uid, process.getgid());
const toolkit = resolve(root, "supabase/tests/fixtures/toolkit.sql");

const sql = (query) => psql(query, database, "postgres");
const json = (query) => {
  const output = sql(query).trim();
  return output ? JSON.parse(output) : null;
};
const pause = (ms) => new Promise((resolvePromise) => setTimeout(resolvePromise, ms));
async function until(read, description, timeoutMs = 180_000, intervalMs = 500) {
  const deadline = Date.now() + timeoutMs;
  let last;
  while (Date.now() < deadline) {
    try {
      const value = await read();
      if (value) return value;
    } catch (error) {
      if (error.fatal) throw error;
      last = error;
    }
    await pause(intervalMs);
  }
  throw new Error(`${description} timed out${last ? `: ${last.message}` : ""}`);
}
const pass = (message) => console.log(`PASS: ${message}`);
// A contract the system does not keep yet. The run continues, then fails.
const gaps = [];
const gap = (message) => {
  gaps.push(message);
  console.log(`GAP: ${message}`);
};

// ---------------------------------------------------------------- workers

// One service process with its output kept for a failure report.
function spawnService(path, env) {
  const service = { output: "", exit: null };
  service.child = spawn(path, [], {
    cwd: root,
    env: { ...process.env, RUST_LOG: "info", ...env },
    stdio: ["ignore", "pipe", "pipe"],
  });
  const record = (data) => (service.output += data.toString());
  service.child.stdout.on("data", record);
  service.child.stderr.on("data", record);
  service.exited = new Promise((resolvePromise) =>
    service.child.on("exit", (code, signal) => resolvePromise((service.exit = { code, signal }))),
  );
  return service;
}
// Wait until a service prints its ready line; one that exits first fails the run.
async function awaitReady(service, line, description) {
  await until(
    () => {
      if (service.exit) throw Object.assign(new Error(`${description} exited`), { fatal: true });
      return service.output.includes(line);
    },
    `${description} startup`,
    60_000,
  );
}
async function crash(service) {
  service.child.kill("SIGKILL");
  await service.exited;
}

const workers = [];
function startWorker() {
  const worker = spawnService(binary, {
    AINIGMA_SANDBOX_WORKER_DATABASE_URL: `postgresql://${workerLogin}:${password}@127.0.0.1:54322/${database}?sslmode=disable`,
    AINIGMA_SANDBOX_RUNTIME: "smolvm",
    AINIGMA_SANDBOX_ARTIFACT_ROOT: dirname(image),
    AINIGMA_SANDBOX_INGRESS_HOST: "tasks.e2e.test",
    AINIGMA_SANDBOX_INGRESS_PORT: "31337",
    AINIGMA_SANDBOX_STATE_DIR: resolve(scratch, "state"),
    AINIGMA_SANDBOX_WORKER_POLL_SECS: "2",
    AINIGMA_SANDBOX_CHALLENGE_SOCKET: socketPath,
    AINIGMA_SANDBOX_EXPECTED_INGRESS_UID: String(uid),
    SMOLVM_DATA_DIR: engineData,
  });
  workers.push(worker);
  return worker;
}
const current = () => workers.at(-1);
const listening = (worker) =>
  awaitReady(worker, "database sandbox worker is listening", "the worker");

// The ingress, on a free loopback port in place of the public 31337.
let ingress;
async function startIngress() {
  const probe = net.createServer();
  await new Promise((resolvePromise) => probe.listen(0, "127.0.0.1", resolvePromise));
  const { port } = probe.address();
  await new Promise((resolvePromise) => probe.close(resolvePromise));
  const service = spawnService(ingressBinary, {
    AINIGMA_INGRESS_DATABASE_URL: `postgresql://${ingressLogin}:${password}@127.0.0.1:54322/${database}?sslmode=disable`,
    AINIGMA_INGRESS_PUBLIC_AUTHORITY: "tasks.e2e.test:31337",
    AINIGMA_INGRESS_LISTEN: `127.0.0.1:${port}`,
  });
  service.port = port;
  await awaitReady(service, "ingress ready", "the ingress");
  return service;
}
const workerLog = () =>
  [
    ...workers.map(
      (worker, index) => `--- worker ${index} ${JSON.stringify(worker.exit)}:\n${worker.output}`,
    ),
    ingress && `--- ingress ${JSON.stringify(ingress.exit)}:\n${ingress.output}`,
  ]
    .filter(Boolean)
    .join("\n");

// A participant's connection: the raw `AINIGMA/1 <ticket>` handshake, then bytes
// that the lab's echo service must return. Resolves with the ingress greeting
// line and whether the payload came back.
function throughIngress(ticket) {
  const payload = `ingress-e2e ${randomUUID()}\n`;
  return new Promise((resolvePromise, reject) => {
    const socket = net.createConnection({ host: "127.0.0.1", port: ingress.port });
    let received = "";
    let greeting = null;
    const finish = (echoed) => {
      socket.destroy();
      resolvePromise({ greeting, echoed });
    };
    socket.setTimeout(15_000);
    socket.once("connect", () => socket.write(`AINIGMA/1 ${ticket}\r\n`));
    socket.on("data", (data) => {
      received += data.toString();
      if (greeting === null) {
        const end = received.indexOf("\n");
        if (end < 0) return;
        greeting = received.slice(0, end);
        received = received.slice(end + 1);
        if (greeting !== "OK") return finish(false);
        socket.write(payload);
      }
      if (received.length >= payload.length) finish(received === payload);
    });
    socket.once("close", () => finish(false));
    socket.once("timeout", () => {
      socket.destroy();
      reject(new Error("the ingress connection timed out"));
    });
    socket.once("error", reject);
  });
}

// ---------------------------------------------------------------- engine

// The engine the first worker resolved, so the harness inspects exactly the
// engine version and data directory the workers use.
function engine(...args) {
  const path = workers[0]?.output.match(/^SmolVM engine: (.+)$/m)?.[1];
  assert(path, "the worker must report its SmolVM engine");
  const result = spawnSync(path, args, {
    encoding: "utf8",
    env: { ...process.env, SMOLVM_DATA_DIR: engineData },
  });
  if (result.status !== 0) throw new Error(`smolvm ${args.join(" ")}: ${result.stderr}`);
  return result.stdout;
}
const machines = () => JSON.parse(engine("machine", "ls", "--json"));
const managed = () =>
  machines().filter((machine) => machine.labels?.["io.ainigma.sandbox.managed"] === "v1");
const running = () => managed().filter((machine) => machine.state === "running");
// The worker names an instance's VM after its instance ID.
const vmName = (instanceId) => `sandbox-${instanceId.replaceAll("-", "")}`;
const vmOf = (instanceId) => machines().find((machine) => machine.name === vmName(instanceId));
const hasMachine = (name) => machines().some((machine) => machine.name === name);
// What the engine runs beside what the database says, for a failure report.
function snapshot() {
  const vms = machines().map(({ name, state, pid, labels }) => ({
    name,
    state,
    pid,
    managed: labels?.["io.ainigma.sandbox.managed"] === "v1",
  }));
  const instances = json(`select coalesce(json_agg(json_build_object('instance_id', instance_id,
    'state', state, 'profile_id', profile_id) order by authorized_at), '[]')
    from private.task_instances`);
  return JSON.stringify({ vms, instances }, null, 2);
}

function echo(port) {
  const payload = `vm-e2e ${randomUUID()}\n`;
  return new Promise((resolvePromise, reject) => {
    const socket = net.createConnection({ host: "127.0.0.1", port });
    let received = "";
    socket.setTimeout(10_000);
    socket.once("connect", () => socket.write(payload));
    socket.on("data", (data) => {
      received += data.toString();
      if (received.length >= payload.length) {
        socket.end();
        resolvePromise(received === payload);
      }
    });
    socket.once("timeout", () => {
      socket.destroy();
      reject(new Error(`echo on ${port} timed out`));
    });
    socket.once("error", reject);
  });
}
function closed(port) {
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
// The loopback port the worker forwards to an instance's VM, from the
// specification the VM records on itself (the worker keeps no file of its own).
function loopbackPort(instanceId) {
  const recorded = vmOf(instanceId)?.labels?.["io.ainigma.sandbox.spec"];
  const port = recorded && JSON.parse(recorded).service?.host_port;
  assert(port, `the worker binds a loopback port for ${instanceId}`);
  return port;
}

// ---------------------------------------------------------------- database

let world;
function as(userId, query) {
  return sql(`begin;
    set local role authenticated;
    set local "request.jwt.claim.sub" = '${userId}';
    ${query}
    commit;`);
}
const instancesOf = (participant) =>
  json(`select coalesce(json_agg(row_to_json(instance) order by instance.authorized_at), '[]')
    from private.task_instances as instance where instance.profile_id = '${participant.profileId}'`);
const liveInstance = (participant) =>
  instancesOf(participant).find((instance) => instance.state !== "stopped") ?? null;
const readyInstance = (participant) => {
  const instance = liveInstance(participant);
  return instance?.state === "ready" ? instance : null;
};
const instanceState = (instanceId) =>
  sql(`select state from private.task_instances where instance_id = '${instanceId}'`).trim();
// The invariant every step must keep: the engine runs exactly the labs the
// database says are ready, by name.
function assertEngineMatchesDatabase(step) {
  const readyVms = json(`select coalesce(json_agg(instance_id), '[]')
    from private.task_instances where state = 'ready'`).map(vmName);
  assert.deepEqual(
    running()
      .map((machine) => machine.name)
      .sort(),
    readyVms.sort(),
    `after ${step}, the engine runs exactly the ready labs`,
  );
}
const openInstances = () =>
  Number(sql(`select count(*) from private.task_instances where state <> 'stopped'`));

// The fake artifact builder: every queued build of the instance task
// commits the real demo image, as the artifact builder would after building.
function completeBuilds() {
  return Number(
    sql(`begin;
    set local role ainigma_artifact_builder;
    do $build$
    declare
      v record;
      v_built integer := 0;
    begin
      loop
        select * into v from private.claim_next_task_work(
          '${builderProcess}', 'build_task_artifact', 300,
          '${JSON.stringify(world.buildable)}'::jsonb);
        exit when not found;
        perform private.register_generated_task_verifier(v.operation_id,
          (v.claim->>'lease_token')::uuid, 'answer', 'vm-e2e-' || v.operation_id, '${world.pepper}');
        perform private.complete_task_artifact_build(v.operation_id,
          (v.claim->>'lease_token')::uuid, '${artifactRef}', '${imageDigest}');
        v_built := v_built + 1;
      end loop;
      perform set_config('e2e.built', v_built::text, true);
    end $build$;
    select current_setting('e2e.built');
    commit;`).trim(),
  );
}
const requestLab = (participant) =>
  as(
    participant.userId,
    `select public.request_task_generation('${world.taskId}', '${world.version}',
      'lab-${participant.key}-${randomUUID()}');`,
  );
const workspaceState = (participant) =>
  as(
    participant.userId,
    `select workspace_state from public.get_my_task_workspace_status('${world.taskId}');`,
  ).trim();

function buildWorld() {
  const output = sql(`begin;
    ${sqlWithIncludes(toolkit)}
    select t.register_pepper();
    select t.publish_tasks(array['delivery-instance']);
    select t.new_person(participant.key),
      t.act('ainigma_maintenance', format(
        'select private.add_offering_membership(t.offering_id(''a''), t.profile(%1$L), ''participant'','
        ' t.profile(''owner''), ''VM e2e participant'')', participant.key))
    from (select 'vm_participant_' || n as key from generate_series(1, ${participantCount}) as n) as participant;
    select 'WORLD|' || json_build_object(
      'offeringId', t.offering_id('a'), 'offeringRouteKey', t.offering('a'),
      'taskId', t.task_id('delivery-instance'),
      'version', t.task_version('delivery-instance'),
      -- What a builder declares from its track contract: exactly this task version.
      'buildable', (select json_agg(json_build_object('track_key', version.track_key,
          'task_key', version.task_key, 'version', version.task_version))
        from private.task_versions as version
        join private.tasks as task
          on task.task_definition_id = version.task_definition_id
        where task.id = t.task_id('delivery-instance')
          and version.task_version = t.task_version('delivery-instance')),
      'pepper', t.id('pepper'), 'ownerUserId', t.user_id('owner'),
      'ownerProfileId', t.profile('owner'),
      'participants', (select json_agg(json_build_object(
          'key', person.key, 'userId', person.user_id, 'profileId', t.profile(person.key))
        order by person.key) from t.people as person where person.key like 'vm_participant_%'));
    drop schema t cascade;
    commit;`);
  world = JSON.parse(output.match(/^WORLD\|(.+)$/m)[1]);
  sql(`select private.configure_task_instance_capacity(${capacity}, 2, 300, 3600, 7200);
    insert into private.worker_hosts (worker_host_id, database_login_role, worker_kind, host_label)
    values ('${randomUUID()}', 'postgres', 'artifact_builder', 'vm-e2e-builder');
    select private.register_worker_task_support(host.worker_host_id, 'instance')
    from private.worker_hosts as host where host.database_login_role = 'postgres';
    set role ainigma_artifact_builder;
    select private.start_worker_process('${builderProcess}');
    reset role;`);
  psql(
    `create role ${workerLogin} login password '${password}';
     grant ainigma_instance_worker to ${workerLogin};`,
    "postgres",
    "supabase_admin",
  );
  sql(`select private.register_worker_host('${workerHostId}', '${workerLogin}', 'instance_worker',
      'vm-e2e-${run}', '${world.offeringId}');
    select private.register_worker_task_support('${workerHostId}', 'instance');`);
  // The ingress, and the one worker endpoint it may open: this worker's socket.
  psql(
    `create role ${ingressLogin} login password '${password}';
     grant ainigma_ingress to ${ingressLogin};`,
    "postgres",
    "supabase_admin",
  );
  sql(`select private.register_ingress_host('${ingressHostId}', '${ingressLogin}',
      'vm-e2e-ingress-${run}', ${uid});
    select private.register_worker_ingress_endpoint('${endpointId}', '${workerHostId}',
      '${randomUUID()}', 'local_unix', '${socketPath}', ${uid}, null, null, null, true);
    select private.bind_ingress_worker_endpoint('${ingressHostId}', '${endpointId}');`);
}
const ingressSessions = (participant) =>
  json(`select coalesce(json_agg(row_to_json(session) order by session.admitted_at), '[]')
    from private.ingress_sessions as session
    where session.profile_id = '${participant.profileId}'`);

// Nothing a lab owned may outlive it: no worker-owned VM, no open control or
// provision operation, no delivery left in a queue, no reserved capacity.
function assertNothingLeft() {
  assert.deepEqual(managed(), [], "every worker-owned VM is deleted");
  assert.equal(openInstances(), 0, "every instance is stopped");
  for (const [table, kind] of [
    ["task_instance_control_operations", null],
    ["task_generation_operations", "provision_instance"],
  ]) {
    const filter = kind ? `and operation_kind = '${kind}'` : "";
    assert.equal(
      sql(
        `select count(*) from private.${table} where status in ('queued', 'claimed') ${filter}`,
      ).trim(),
      "0",
      `no ${kind ?? "cleanup"} is still open`,
    );
  }
  for (const queue of ["provision_instance", "cleanup_instance"]) {
    assert.equal(sql(`select count(*) from pgmq.q_${queue}`).trim(), "0", `${queue} is drained`);
  }
}

// ---------------------------------------------------------------- scenarios

let clone;
let failed = false;
try {
  clone = cloneDatabase(database);
  buildWorld();
  const participants = world.participants;

  await listening(startWorker());
  // A machine this worker did not create shares its engine. The worker must
  // never adopt, stop or delete it.
  const foreign = `foreign-${run}`;
  engine("machine", "create", "--name", foreign, "--image", image);
  pass("a worker with the SmolVM runtime starts on the engine its SDK resolved");

  // 1. A batch of participants request labs; capacity admits all but one.
  for (const participant of participants) requestLab(participant);
  assert.equal(completeBuilds(), participantCount, "every participant's build is committed");
  await until(
    () => participants.filter(readyInstance).length === capacity,
    `${capacity} labs ready`,
  );
  await pause(5_000);
  const ready = participants.filter(readyInstance);
  assert.equal(ready.length, capacity, "capacity bounds the batch");
  const waiting = participants.find((participant) => !readyInstance(participant));
  assert.equal(liveInstance(waiting), null, "the participant over capacity has no lab yet");
  assert.equal(workspaceState(waiting), "waiting_for_capacity");
  assertEngineMatchesDatabase("the batch");
  for (const participant of ready) {
    const instance = readyInstance(participant);
    assert.equal(instance.connection_host, "tasks.e2e.test");
    assert.equal(instance.connection_port, 31337);
    assert.equal(instance.provider_instance_ref, `smolvm:${instance.instance_id}`);
    assert(await echo(loopbackPort(instance.instance_id)), "each lab serves its participant");
  }
  pass(
    `${capacity} of ${participantCount} labs boot concurrently and serve; the last waits for capacity`,
  );

  // 2. A participant reaches their lab the way they would: through the ingress,
  //    with the ticket the database issued them. The bytes cross the ingress,
  //    the worker's challenge socket and the VM. A wrong ticket gets nothing.
  ingress = await startIngress();
  const visitor = ready.at(-1);
  const visited = readyInstance(visitor);
  const ticket = as(visitor.userId, `select ticket from public.get_my_ingress_ticket();`).trim();
  assert.match(ticket, /^ain1_/, "the participant holds a challenge ticket");
  const connection = await throughIngress(ticket);
  assert.equal(connection.greeting, "OK", "the ingress admits the participant's ticket");
  assert(connection.echoed, "the participant's bytes reach the lab and come back");
  const session = ingressSessions(visitor).at(-1);
  assert.equal(
    session?.instance_id,
    visited.instance_id,
    "the session serves the participant's lab",
  );
  await until(
    () => ingressSessions(visitor).at(-1)?.state === "closed",
    "the ingress session closing",
    30_000,
  );
  const unissuedTicket = `ain1_${randomBytes(32).toString("base64url")}`;
  const refused = await throughIngress(unissuedTicket);
  assert.match(refused.greeting ?? "", /^ERR unauthorized/, "a wrong ticket is refused");
  assert(!refused.echoed);
  pass(
    "a participant reaches their lab through the ingress with their ticket; a wrong one is refused",
  );

  // 3. A participant stops their lab: its VM is destroyed and the waiting participant
  //    gets the freed capacity without asking again.
  const stopped = readyInstance(ready[0]);
  const stoppedPort = loopbackPort(stopped.instance_id);
  as(
    ready[0].userId,
    `select public.request_task_instance_stop('${stopped.instance_id}', 'stop-${run}');`,
  );
  await until(() => instanceState(stopped.instance_id) === "stopped", "stopped lab cleanup");
  assert.equal(vmOf(stopped.instance_id), undefined, "the stopped lab's VM is deleted");
  assert(await closed(stoppedPort), "its loopback port is closed");
  const admitted = await until(() => readyInstance(waiting), "the waiting participant's lab");
  assert(await echo(loopbackPort(admitted.instance_id)));
  assertEngineMatchesDatabase("the stop");
  pass("a stopped lab is destroyed and its capacity goes to the waiting participant");

  // Lose a VM while the worker is down. Its row is still ready on startup.
  const survivorPid = vmOf(visited.instance_id).pid;
  await crash(current());
  engine("machine", "delete", "--name", vmName(admitted.instance_id), "--force");
  assert.equal(vmOf(admitted.instance_id), undefined);
  assert.equal(instanceState(admitted.instance_id), "ready");
  await listening(startWorker());
  await until(
    () => instanceState(admitted.instance_id) === "stopped",
    "cleanup of the offline loss",
    60_000,
  );
  await crash(current());
  await listening(startWorker());
  assert.equal(
    sql(`select count(*) from private.task_instance_control_operations
      where instance_id = '${admitted.instance_id}' and status = 'completed'`).trim(),
    "1",
    "repeated recovery completes exactly one cleanup",
  );
  assert.equal(vmOf(visited.instance_id).pid, survivorPid);
  assert((await throughIngress(ticket)).echoed, "the surviving VM still serves its participant");
  as(
    waiting.userId,
    `select public.request_task_instance_restart('${admitted.instance_id}', 'after-offline-loss-${run}');`,
  );
  assert.equal(completeBuilds(), 1);
  await until(() => readyInstance(waiting), "a replacement using the released capacity");
  assertEngineMatchesDatabase("recovery from an offline loss");
  pass("a restart cleans up an offline loss once, preserves the survivor and releases capacity");

  // 4. A participant's membership is revoked: their lab ends with it.
  const revoked = readyInstance(ready[1]);
  sql(`select private.transition_offering_membership('${world.offeringId}', '${ready[1].profileId}',
    'participant', 'revoked', '${world.ownerProfileId}', 'VM e2e revocation');`);
  // The revocation ends the lab in the same transaction; a fast worker may
  // already have finished its cleanup.
  assert(
    ["cleanup_pending", "stopped"].includes(instanceState(revoked.instance_id)),
    "revocation ends the lab",
  );
  await until(() => instanceState(revoked.instance_id) === "stopped", "revoked lab cleanup");
  assert.equal(vmOf(revoked.instance_id), undefined, "the revoked lab's VM is deleted");
  assertEngineMatchesDatabase("the revocation");
  pass("revoking a membership destroys that participant's lab");

  // 5. The worker crashes with labs running. The VMs survive, and the next
  //    worker process adopts them without booting anything again.
  const survivors = participants.filter(readyInstance);
  const pids = Object.fromEntries(
    survivors.map((participant) => {
      const instanceId = readyInstance(participant).instance_id;
      return [instanceId, vmOf(instanceId).pid];
    }),
  );
  await crash(current());
  assert.equal(running().length, survivors.length, "the VMs outlive the crashed worker");
  await listening(startWorker());
  await pause(8_000);
  for (const participant of survivors) {
    const instance = readyInstance(participant);
    assert(instance, "the lab stays ready across the crash");
    const machine = vmOf(instance.instance_id);
    assert.equal(machine.state, "running");
    assert.equal(machine.pid, pids[instance.instance_id], "the adopted VM is the same process");
    assert(await echo(loopbackPort(instance.instance_id)));
  }
  assertEngineMatchesDatabase("the crash");
  pass("labs survive a worker crash and the next worker adopts them as they are");

  // 6. A participant restarts their lab and the worker crashes while the new lab
  //    is provisioning. The next worker completes or fails it; nothing leaks.
  const restarting = survivors[0];
  const oldLab = readyInstance(restarting);
  as(
    restarting.userId,
    `select public.request_task_instance_restart('${oldLab.instance_id}', 'restart-${run}');`,
  );
  await until(() => instanceState(oldLab.instance_id) === "stopped", "old lab cleanup on restart");
  assert.equal(vmOf(oldLab.instance_id), undefined, "the replaced lab's VM is deleted");
  assert.equal(completeBuilds(), 1, "the restart's successor build is committed");
  const successor = await until(() => liveInstance(restarting), "the successor lab");
  const interrupted = successor.state === "provisioning";
  await crash(current());
  await listening(startWorker());
  const resolved = await until(() => {
    const instance = instancesOf(restarting).find(
      (candidate) => candidate.instance_id === successor.instance_id,
    );
    return ["ready", "stopped"].includes(instance?.state) ? instance : null;
  }, "the successor resolving after the crash");
  if (resolved.state === "ready") {
    assert(await echo(loopbackPort(resolved.instance_id)), "the recovered lab serves");
  } else {
    assert.equal(vmOf(resolved.instance_id), undefined, "a failed provision leaves no VM");
  }
  const live = participants.filter(readyInstance);
  assertEngineMatchesDatabase("the interrupted restart");
  pass(
    `a restart replaces the lab; a crash ${interrupted ? "during" : "after"} its provision ` +
      `leaves it ${resolved.state} with no stray VM`,
  );

  // 7. A lab dies underneath the worker. Its next liveness pass reports it,
  //    and the cleanup that releases the participant's capacity runs at once.
  const dying = readyInstance(live.at(-1));
  process.kill(vmOf(dying.instance_id).pid, "SIGKILL");
  await until(
    () => instanceState(dying.instance_id) === "stopped",
    "the dead lab being cleaned up",
    60_000,
  );
  assert.equal(vmOf(dying.instance_id), undefined, "the dead lab's VM is deleted");
  assertEngineMatchesDatabase("the dead lab");
  pass("a lab whose VM was killed is reported and cleaned up");

  // 8. A lab reaches its lifetime and is destroyed then, with no one asking.
  //    Restarting the lab stopped in step 3 boots it under a 60-second cap.
  sql(`select private.configure_task_instance_capacity(${capacity}, 2, 300, 60, 7200);`);
  as(
    ready[0].userId,
    `select public.request_task_instance_restart('${stopped.instance_id}', 'relaunch-${run}');`,
  );
  assert.equal(completeBuilds(), 1, "the relaunch build is committed");
  const shortLived = await until(() => readyInstance(ready[0]), "the short-lived lab");
  assert(
    Date.parse(shortLived.expires_at) - Date.parse(shortLived.authorized_at) <= 60_000,
    "the lifetime cap bounds the lab",
  );
  await until(
    () => instanceState(shortLived.instance_id) === "stopped",
    "the lab ending at its expiry",
    120_000,
  );
  assert.equal(vmOf(shortLived.instance_id), undefined, "the expired lab's VM is deleted");
  pass("a lab is destroyed at its expiry without anyone asking");

  // 9. The worker is down when the participants stop what remains. The cleanups
  //    wait durably and run once a worker is up.
  sql(`select private.configure_task_instance_capacity(${capacity}, 2, 300, 3600, 7200);`);
  await crash(current());
  const remaining = participants
    .filter(liveInstance)
    .map((participant) => [participant, liveInstance(participant)]);
  assert(remaining.length > 0, "labs remain to stop while no worker runs");
  for (const [participant, lab] of remaining) {
    as(
      participant.userId,
      `select public.request_task_instance_stop('${lab.instance_id}', 'offline-${participant.key}');`,
    );
    assert.equal(instanceState(lab.instance_id), "cleanup_pending", "the stop waits for a worker");
  }
  await pause(3_000);
  assert(remaining.every(([, lab]) => instanceState(lab.instance_id) === "cleanup_pending"));
  await listening(startWorker());
  await until(() => openInstances() === 0, "the offline cleanups", 120_000);
  for (const [, lab] of remaining) {
    assert.equal(vmOf(lab.instance_id), undefined, "each stopped lab's VM is deleted");
  }
  pass("stops requested while no worker runs wait durably, and run when one starts");

  // 10. The worker crashes in the middle of destroying a lab. The next worker
  //    takes the interrupted cleanup over and finishes it.
  const relaunch = (key, participant = ready[0]) => {
    const lab = instancesOf(participant).at(-1);
    as(
      participant.userId,
      `select public.request_task_instance_restart('${lab.instance_id}', '${key}-${run}');`,
    );
    assert.equal(completeBuilds(), 1, "the relaunch build is committed");
  };
  relaunch("before-cleanup-crash");
  const doomed = await until(() => readyInstance(ready[0]), "a lab to destroy");
  as(
    ready[0].userId,
    `select public.request_task_instance_stop('${doomed.instance_id}', 'cleanup-crash-${run}');`,
  );
  const claimedCleanup = await until(
    () =>
      sql(`select status from private.task_instance_control_operations
        where instance_id = '${doomed.instance_id}' and status in ('claimed', 'completed')
        order by requested_at desc limit 1`).trim(),
    "the cleanup being claimed",
    60_000,
    50,
  );
  await crash(current());
  await listening(startWorker());
  await until(() => instanceState(doomed.instance_id) === "stopped", "the taken-over cleanup");
  assert.equal(vmOf(doomed.instance_id), undefined, "the interrupted cleanup still deletes the VM");
  assertEngineMatchesDatabase("the cleanup crash");
  pass(
    claimedCleanup === "claimed"
      ? "a cleanup interrupted by a worker crash is taken over and finished"
      : "a cleanup finished before the crash stays finished across it",
  );

  assertNothingLeft();
  assert(hasMachine(foreign), "the foreign machine is untouched");
  pass("nothing is left behind, and a machine the worker does not own is never touched");

  // 11. A participant stops their lab while it is still provisioning. The stop
  //     ends the provision, and the lab's cleanup removes whatever was booted.
  // The participant who waited in step 3 runs these two, so the one whose
  // membership step 13 revokes stays under the lab request rate limit.
  relaunch("before-provisioning-stop", waiting);
  const provisioning = await until(
    () => liveInstance(waiting),
    "the lab entering provisioning",
    60_000,
    50,
  );
  as(
    waiting.userId,
    `select public.request_task_instance_stop('${provisioning.instance_id}', 'provisioning-stop-${run}');`,
  );
  await until(
    () => instanceState(provisioning.instance_id) === "stopped",
    "the lab stopped while provisioning",
    90_000,
  );
  assert.equal(
    vmOf(provisioning.instance_id),
    undefined,
    "a stopped provisioning lab leaves no VM",
  );
  assertEngineMatchesDatabase("the stop during provisioning");
  pass(`a lab stopped while ${provisioning.state} leaves no lab and no VM`);

  // 12. A participant restarts a ready lab and stops it straight away, while the
  //     restart's cleanup may already be running. The stop joins that cleanup
  //     and no replacement lab starts.
  // The lab stopped while provisioning never had a ready generation to
  // restart, so the participant asks for a new lab.
  requestLab(waiting);
  assert.equal(completeBuilds(), 1, "the new lab's build is committed");
  const restarted = await until(() => readyInstance(waiting), "a lab to restart");
  as(
    waiting.userId,
    `select public.request_task_instance_restart('${restarted.instance_id}', 'restart-then-stop-${run}');`,
  );
  as(
    waiting.userId,
    `select public.request_task_instance_stop('${restarted.instance_id}', 'stop-after-restart-${run}');`,
  );
  await until(
    () => instanceState(restarted.instance_id) === "stopped",
    "the restarted lab stopping",
    90_000,
  );
  await pause(5_000);
  assert.equal(liveInstance(waiting), null, "the stop cancels the replacement lab");
  assert.equal(vmOf(restarted.instance_id), undefined, "the stopped lab leaves no VM");
  assertEngineMatchesDatabase("the stop after a restart");
  pass("a stop right after a restart ends the lab, and no replacement starts");

  // 13. The membership is revoked while the participant's lab is still being
  //     provisioned. The lab must not survive the revocation.
  relaunch("before-revocation");
  const booting = await until(
    () => liveInstance(ready[0]),
    "the lab entering provisioning",
    60_000,
    50,
  );
  const bootingState = booting.state;
  sql(`select private.transition_offering_membership('${world.offeringId}', '${ready[0].profileId}',
    'participant', 'revoked', '${world.ownerProfileId}', 'VM e2e revocation during provisioning');`);
  const revokedState = await until(
    () => instanceState(booting.instance_id) === "stopped" && "stopped",
    "the revoked lab ending",
    90_000,
  ).catch(() => instanceState(booting.instance_id));
  if (revokedState === "stopped" && !vmOf(booting.instance_id)) {
    pass(`revoking a membership while its lab is ${bootingState} leaves no lab and no VM`);
  } else {
    gap(
      `revoking a membership while its lab is ${bootingState} leaves it '${revokedState}' ` +
        `after 90 seconds${vmOf(booting.instance_id) ? ", with its VM" : ""}`,
    );
  }

  if (gaps.length) {
    failed = true;
    console.log(
      `${gaps.length} lifecycle gap(s) remain:\n${gaps.map((text) => `  - ${text}`).join("\n")}`,
    );
  }
} catch (error) {
  failed = true;
  console.error(error);
  try {
    console.error(snapshot());
  } catch (snapshotError) {
    console.error(`no snapshot: ${snapshotError.message}`);
  }
  console.error(workerLog());
} finally {
  for (const worker of workers) if (!worker.exit) await crash(worker);
  if (ingress && !ingress.exit) await crash(ingress);
  // Everything in the private engine data directory belongs to this run.
  try {
    if (workers.length) {
      for (const machine of machines())
        engine("machine", "delete", "--name", machine.name, "--force");
    }
  } catch (error) {
    console.error(`warning: could not clear the test engine: ${error.message}`);
  }
  try {
    clone?.drop();
    psql(
      `drop role if exists ${workerLogin}; drop role if exists ${ingressLogin};`,
      "postgres",
      "supabase_admin",
    );
  } catch (error) {
    console.error(`warning: could not remove the disposable database: ${error.message}`);
  }
  rmSync(scratch, { recursive: true, force: true });
}
process.exit(failed ? 1 : 0);
