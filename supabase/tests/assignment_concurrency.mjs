// Run manually: vp exec node supabase/tests/assignment_concurrency.mjs
// Clones the local database into a disposable database in the same container;
// never resets or writes application data in the development database.
import { spawn, spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";

const container = process.env.SUPABASE_DB_CONTAINER || "supabase_db_supabase";
const database = `ainigma_assignment_concurrency_${process.pid}`;
const ownerLogin = `assignment_owner_test_${process.pid}`;
const otherLogin = `assignment_other_test_${process.pid}`;
const ingressLogin = `assignment_ingress_test_${process.pid}`;
const password = randomUUID();
const docker = (...args) => ["exec", "-i", "-e", `PGPASSWORD=${password}`, container, ...args];
const transport = (user) =>
  [ownerLogin, otherLogin, ingressLogin].includes(user) ? ["-h", "127.0.0.1"] : [];
function run(args, input = "") {
  const result = spawnSync("docker", docker(...args), {
    input,
    encoding: "utf8",
    maxBuffer: 128 * 1024 * 1024,
  });
  if (result.status !== 0) throw new Error(result.stderr || "Docker command failed");
  return result.stdout;
}
function sql(query, db = database, user = "postgres") {
  return run(
    ["psql", ...transport(user), "-X", "-qAt", "-U", user, "-d", db, "-v", "ON_ERROR_STOP=1"],
    query,
  );
}
function connection(query, user = "postgres") {
  const child = spawn(
    "docker",
    docker(
      "psql",
      ...transport(user),
      "-X",
      "-qAt",
      "-U",
      user,
      "-d",
      database,
      "-v",
      "ON_ERROR_STOP=1",
    ),
  );
  let stdout = "",
    stderr = "";
  const listeners = [];
  child.stdout.on("data", (data) => {
    stdout += data;
    for (const listener of listeners) listener();
  });
  child.stderr.on("data", (data) => {
    stderr += data;
  });
  const done = new Promise((resolve, reject) => {
    child.on("error", reject);
    child.on("exit", (code) => (code === 0 ? resolve(stdout) : reject(new Error(stderr))));
  });
  // Attach immediately so a failing first transaction cannot become unhandled.
  done.catch(() => {});
  child.stdin.write("set statement_timeout = '8s'; set lock_timeout = '5s';\n" + query);
  return {
    child,
    done,
    marker: (marker) =>
      new Promise((resolve, reject) => {
        const timer = setTimeout(
          () => reject(new Error(`Missing session marker ${marker}: ${stderr}`)),
          6000,
        );
        const check = () => {
          if (stdout.includes(marker)) {
            clearTimeout(timer);
            resolve();
          }
        };
        listeners.push(check);
        check();
      }),
  };
}
async function waitForLock(applicationName) {
  for (let attempt = 0; attempt < 60; attempt++) {
    if (
      sql(`select count(*) from pg_stat_activity where datname=current_database()
      and application_name='${applicationName}' and wait_event_type='Lock'`).trim() === "1"
    ) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  throw new Error(`${applicationName} must wait at the course gate`);
}
const testPersonas = JSON.parse(
  readFileSync(new URL("../dev-personas.json", import.meta.url), "utf8"),
);
const learnerAuthUserId = testPersonas.find((persona) => persona.key === "memberCourseA")?.userId;
assert(learnerAuthUserId, "memberCourseA development persona must exist");
const learner = `set local role authenticated; select set_config('request.jwt.claim.sub', '${learnerAuthUserId}', true);`;
let created = false;
let rolesCreated = false;
const sessions = [];
try {
  assert.equal(
    sql(`select count(*) from pg_database where datname = '${database}'`, "postgres"),
    "0\n",
  );
  sql(`create database ${database};`, "postgres", "supabase_admin");
  created = true;
  const dump = run([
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
  const authContext = readFileSync(new URL("./fixtures/auth_context.sql", import.meta.url), "utf8");
  const seedIdentities = readFileSync(
    new URL("./fixtures/seed_identities.sql", import.meta.url),
    "utf8",
  ).replace("\\ir auth_context.sql", authContext);
  const fixture = readFileSync(
    new URL("./18_assignment_worker_delivery.test.sql", import.meta.url),
    "utf8",
  ).replace("\\ir fixtures/seed_identities.sql", seedIdentities);
  const boundary = fixture.indexOf(
    "update private.assignment_instances\nset expires_at = clock_timestamp()",
  );
  assert(boundary > 0, "instance fixture boundary must exist");
  const setup = sql(fixture.slice(0, boundary) + "\ncommit;");
  assert(!setup.includes("not ok"), "instance setup assertions must pass");
  const instance = JSON.parse(
    sql(`select row_to_json(i) from private.assignment_instances i
    join private.assignments a on a.id=i.assignment_id where a.assignment_key='delivery-instance';`),
  );
  const processGeneration = sql(`select current_process_generation from private.worker_hosts
    where worker_host_id='${instance.worker_host_id}'`).trim();
  assert(processGeneration, "the instance fixture must leave an active worker process");

  sql(
    `begin; create role ${ownerLogin} login password '${password}'; create role ${otherLogin} login password '${password}';
    create role ${ingressLogin} login password '${password}';
    grant ainigma_instance_worker to ${ownerLogin}, ${otherLogin};
    grant ainigma_ingress to ${ingressLogin}; commit;`,
    "postgres",
    "supabase_admin",
  );
  rolesCreated = true;
  sql(`update private.worker_hosts set database_login_role='${ownerLogin}' where worker_host_id='${instance.worker_host_id}';`);

  // Real, separately authenticated relay connections exercise the lifetime
  // policy. Fixture SQL moves time; only the real RPCs extend the lab.
  const ingressHost = randomUUID();
  const ingressProcess = randomUUID();
  const endpoint = randomUUID();
  const endpointGeneration = randomUUID();
  const challengeSession = randomUUID();
  sql(`select private.register_ingress_host('${ingressHost}', '${ingressLogin}', 'lifetime-test', 621);
    select private.register_worker_ingress_endpoint('${endpoint}', '${instance.worker_host_id}',
      '${endpointGeneration}', 'local_unix', '/run/ainigma-challenge/lifetime-test.sock', 622,
      null, null, null, true);
    select private.bind_ingress_worker_endpoint('${ingressHost}', '${endpoint}');
    select private.ensure_learner_challenge_credential('${instance.profile_id}');
    update private.assignment_instance_capacity set max_lifetime_seconds=2700, max_absolute_lifetime_seconds=7200;
    update private.assignment_instances set expires_at=clock_timestamp()+interval '4 minutes'
    where instance_id='${instance.instance_id}';`);
  sql(`select private.start_ingress_process('${ingressProcess}');`, database, ingressLogin);
  const digest = sql(`select encode(token_digest, 'hex') from private.learner_challenge_credentials
    where profile_id='${instance.profile_id}'`).trim();
  const admission = JSON.parse(
    sql(
      `select row_to_json(r) from private.admit_challenge_connection(
      decode('${digest}', 'hex'), '${challengeSession}', '${ingressProcess}') r;`,
      database,
      ingressLogin,
    ),
  );
  assert(admission.admitted, "the restricted ingress must admit the test connection");
  const expiry = () =>
    JSON.parse(sql(`select to_json(expires_at) from private.assignment_instances
    where instance_id='${instance.instance_id}'`));
  assert(
    Date.parse(admission.hard_deadline_at) > Date.parse(expiry()),
    "the fixed session deadline must not capture the adjustable lab expiry",
  );
  assert(
    JSON.parse(
      sql(
        `select row_to_json(r) from private.claim_worker_challenge_session(
        '${challengeSession}', '${processGeneration}') r;`,
        database,
        ownerLogin,
      ),
    ).claimed,
    "the restricted owning worker must claim the connection",
  );
  const renewalSql = (generation, input = 0) => `select row_to_json(r) from private.renew_challenge_sessions(
    '${generation}', '[{"session_id":"${challengeSession}","input_bytes":${input},"output_bytes":0}]'::jsonb) r;`;
  const renewWorker = () => JSON.parse(sql(renewalSql(processGeneration), database, ownerLogin));
  const renewIngress = () => JSON.parse(sql(renewalSql(ingressProcess), database, ingressLogin));
  const setRemaining = (remaining) =>
    sql(`update private.assignment_instances
    set expires_at=clock_timestamp()+interval '${remaining}' where instance_id='${instance.instance_id}';`);

  setRemaining("6 minutes");
  let before = expiry();
  assert(renewWorker().renewed);
  assert.equal(expiry(), before, "renewals outside the five-minute window must not extend a lab");
  setRemaining("4 minutes");
  before = expiry();
  assert(renewIngress().renewed);
  assert.equal(expiry(), before, "ingress alone must not extend the worker's lab");
  const extended = renewWorker();
  assert(extended.renewed);
  assert.equal(
    Date.parse(expiry()) - Date.parse(before),
    15 * 60 * 1000,
    "an active worker renewal adds fifteen minutes to the previous expiry",
  );
  assert.equal(
    extended.hard_deadline_at,
    admission.hard_deadline_at,
    "extending the lab must preserve the connection duration cap",
  );
  before = expiry();
  assert(renewWorker().renewed);
  assert.equal(expiry(), before, "a repeated renewal must not stack another extension");
  const expiryControl = sql(`select control_operation_id from private.assignment_instance_control_operations
    where instance_id='${instance.instance_id}' and status='queued'`).trim();
  assert.equal(
    sql(
      `select count(*) from private.claim_assignment_instance_cleanup(
      '${expiryControl}', '${processGeneration}');`,
      database,
      ownerLogin,
    ).trim(),
    "0",
    "scheduled cleanup must defer to the extended expiry",
  );
  assert.equal(expiry(), before);

  // Two actual worker connections reach the same threshold concurrently.
  setRemaining("4 minutes");
  before = expiry();
  const renewals = [
    connection(renewalSql(processGeneration), ownerLogin),
    connection(renewalSql(processGeneration), ownerLogin),
  ];
  sessions.push(...renewals);
  for (const renewal of renewals) renewal.child.stdin.end();
  for (const result of await Promise.all(renewals.map((renewal) => renewal.done))) {
    assert(JSON.parse(result).renewed);
  }
  assert.equal(
    Date.parse(expiry()) - Date.parse(before),
    15 * 60 * 1000,
    "concurrent renewals must produce only one extension",
  );

  setRemaining("4 minutes");
  before = expiry();
  const invalid = JSON.parse(
    sql(
      `begin; ${renewalSql(processGeneration, admission.max_input_bytes + 1)} rollback;`,
      database,
      ownerLogin,
    ),
  );
  assert.equal(invalid.renewed, false, "invalid usage counters must refuse renewal");
  assert.equal(expiry(), before, "a refused renewal must not extend the lab");

  sql(`update private.assignment_instances
    set authorized_at=clock_timestamp()-interval '117 minutes', expires_at=clock_timestamp()+interval '2 minutes'
    where instance_id='${instance.instance_id}';`);
  const absoluteCap = JSON.parse(
    sql(`select to_json(i.authorized_at+make_interval(secs=>c.max_absolute_lifetime_seconds))
    from private.assignment_instances i cross join private.assignment_instance_capacity c
    where i.instance_id='${instance.instance_id}' and c.capacity_key;`),
  );
  assert(renewWorker().renewed);
  assert.equal(
    expiry(),
    absoluteCap,
    "the absolute lifetime must stay anchored to original authorization",
  );
  assert(renewWorker().renewed);
  assert.equal(expiry(), absoluteCap, "renewals at the cap must not move it");

  const groupId = sql(`select assignment_group_id from private.assignments where id='${instance.assignment_id}'`).trim();
  const submissionDeadline = sql(`select submission_deadline::text from private.assignment_groups where id='${groupId}'`).trim();
  sql(`update private.assignment_instances set authorized_at='${instance.authorized_at}'
    where instance_id='${instance.instance_id}';
    update private.assignment_groups set submission_deadline=clock_timestamp()+interval '3 minutes' where id='${groupId}';`);
  setRemaining("2 minutes");
  const deadline = JSON.parse(
    sql(`select to_json(submission_deadline) from private.assignment_groups where id='${groupId}'`),
  );
  const capped = renewWorker();
  assert(capped.renewed);
  assert.equal(expiry(), deadline, "the submission deadline must override an extension");
  const ingressCapped = renewIngress();
  assert(ingressCapped.renewed);
  for (const renewal of [capped, ingressCapped]) {
    assert(
      Date.parse(renewal.lease_expires_at) <= Date.parse(deadline),
      "both relay leases must end by the lab expiry even without another renewal",
    );
  }
  sql(`update private.assignment_groups set submission_deadline='${submissionDeadline}' where id='${groupId}';`);

  // Exercise lease expiry independently of the fixed session deadline.
  sql(`update private.assignment_instances
    set authorized_at=clock_timestamp()-interval '119 minutes 40 seconds', expires_at=clock_timestamp()+interval '15 seconds'
    where instance_id='${instance.instance_id}';`);
  for (const renewal of [renewWorker(), renewIngress()]) {
    assert(renewal.renewed);
    assert(
      Date.parse(renewal.lease_expires_at) <= Date.parse(expiry()),
      "a short lab expiry must cap each relay lease independently of the session deadline",
    );
  }
  sql(`update private.assignment_instances set authorized_at='${instance.authorized_at}'
    where instance_id='${instance.instance_id}';`);
  setRemaining("6 minutes");
  assert(renewWorker().renewed);
  assert(renewIngress().renewed);

  setRemaining("-1 second");
  before = expiry();
  const expired = JSON.parse(
    sql(`begin; ${renewalSql(processGeneration)} rollback;`, database, ownerLogin),
  );
  assert.equal(expired.renewed, false, "an expired lab must not be renewed");
  assert.equal(expiry(), before, "renewal must never resurrect an expired lab");

  setRemaining("4 minutes");
  before = expiry();
  const stopping = connection(`begin; ${learner}
    select public.request_assignment_instance_stop('${instance.instance_id}', 'lifetime-race-stop');
    \\echo cleanup-held\n`);
  sessions.push(stopping);
  await stopping.marker("cleanup-held");
  const lateRenewal = connection(
    `set application_name='assignment_lifetime_cleanup_race'; ${renewalSql(processGeneration)}`,
    ownerLogin,
  );
  sessions.push(lateRenewal);
  lateRenewal.child.stdin.end();
  await waitForLock("assignment_lifetime_cleanup_race");
  stopping.child.stdin.end("commit;\n");
  await stopping.done;
  assert.equal(
    JSON.parse(await lateRenewal.done).renewed,
    false,
    "a renewal racing with committed cleanup must fail closed",
  );
  assert.equal(expiry(), before, "cleanup makes the lab expiry immutable");
  // Restore the isolated fixture for the existing restart/cleanup scenarios.
  sql(`delete from private.challenge_ingress_sessions where session_id='${challengeSession}';
    update private.assignment_instances set state='ready', expires_at='${instance.expires_at}'
    where instance_id='${instance.instance_id}';`);
  console.log("PASS: restricted relay renewals extend labs once, respect caps and never revive cleanup");

  // Hold the course and learner-state locks at the precise ordering boundary.
  // Without the course-first restart gate, restart can take generation then
  // wait on state while submission waits on generation.
  const first = connection(`begin;
    select private.lock_assignment_execution('${instance.course_id}', '${instance.profile_id}', false);
    select 1 from private.assignment_learner_states where profile_id='${instance.profile_id}'
      and assignment_id='${instance.assignment_id}' for update;
    \\echo state-held
  `);
  sessions.push(first);
  await first.marker("state-held");
  const second = connection(`set application_name='assignment_restart_race'; begin; ${learner}
    select public.request_assignment_instance_restart('${instance.instance_id}', 'concurrent-restart'); commit;
  `);
  sessions.push(second);
  second.child.stdin.end();
  await waitForLock("assignment_restart_race");
  first.child.stdin.end(
    `${learner} select public.submit_assignment_answer('${instance.assignment_id}', 'wrong', 'concurrent-answer'); commit;\n`,
  );
  await Promise.all([first.done, second.done]);
  console.log("PASS: simultaneous submission/restart serialize without deadlock");

  sql(`select private.register_worker_host(
      '71000000-0000-0000-0000-000000000099',
      '${otherLogin}',
      'instance_worker',
      'other-test-host',
      '${instance.course_id}'
    );`);
  sql(
    "select private.start_worker_process('71000000-0000-0000-0000-000000000199');",
    database,
    otherLogin,
  );
  const control = sql(
    `select control_operation_id from private.assignment_instance_control_operations where instance_id='${instance.instance_id}' and status='queued'`,
  ).trim();
  assert.equal(
    sql(
      "select count(*) from private.claim_next_assignment_work('71000000-0000-0000-0000-000000000199','cleanup_instance');",
      database,
      otherLogin,
    ).trim(),
    "0",
  );
  assert.throws(
    () =>
      sql(
        `select private.claim_assignment_instance_cleanup('${control}', '71000000-0000-0000-0000-000000000199');`,
        database,
        otherLogin,
      ),
    /instance_cleanup_host_mismatch/,
  );
  const claim = JSON.parse(
    sql(
      `select row_to_json(c) from private.claim_assignment_instance_cleanup('${control}', '${processGeneration}') c;`,
      database,
      ownerLogin,
    ),
  );
  console.log("PASS: separate restricted LOGINs cannot claim another host cleanup");

  const maintenance = connection(`begin;
    select private.lock_assignment_execution('${instance.course_id}', '${instance.profile_id}', false);
    select 1 from private.assignment_instances where instance_id='${instance.instance_id}' for update;
    \\echo instance-held
  `);
  sessions.push(maintenance);
  await maintenance.marker("instance-held");
  const completion = connection(
    `set application_name='assignment_cleanup_race'; begin;
    select private.complete_assignment_instance_cleanup('${control}','${claim.lease_token}',
      '${instance.instance_id}','${instance.instance_incarnation}'); commit;
  `,
    ownerLogin,
  );
  sessions.push(completion);
  completion.child.stdin.end();
  await waitForLock("assignment_cleanup_race");
  maintenance.child.stdin.end("commit;\n");
  await Promise.all([maintenance.done, completion.done]);
  assert.equal(
    sql(
      `select state from private.assignment_instances where instance_id='${instance.instance_id}'`,
    ).trim(),
    "stopped",
  );
  console.log("PASS: simultaneous cleanup event processing serializes without deadlock");
} finally {
  for (const session of sessions) {
    if (session.child.exitCode === null) session.child.kill();
  }
  if (created) sql(`drop database ${database} with (force);`, "postgres", "supabase_admin");
  if (rolesCreated)
    sql(
      `drop role ${ownerLogin}; drop role ${otherLogin}; drop role ${ingressLogin};`,
      "postgres",
      "supabase_admin",
    );
}
