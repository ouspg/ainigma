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
const password = randomUUID();
const docker = (...args) => ["exec", "-i", "-e", `PGPASSWORD=${password}`, container, ...args];
const transport = (user) => (user === ownerLogin || user === otherLogin ? ["-h", "127.0.0.1"] : []);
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
  for (let n = 0; n < 60; n++) {
    if (
      sql(
        "select count(*) from pg_stat_activity where datname=current_database() and application_name='assignment_restart_race' and wait_event_type='Lock'",
      ).trim() === "1"
    )
      break;
    await new Promise((resolve) => setTimeout(resolve, 25));
    assert(n < 59, "restart must wait at the course gate");
  }
  first.child.stdin.end(
    `${learner} select public.submit_assignment_answer('${instance.assignment_id}', 'wrong', 'concurrent-answer'); commit;\n`,
  );
  await Promise.all([first.done, second.done]);
  console.log("PASS: simultaneous submission/restart serialize without deadlock");

  sql(
    `begin; create role ${ownerLogin} login password '${password}'; create role ${otherLogin} login password '${password}';
    grant ainigma_instance_worker to ${ownerLogin}, ${otherLogin}; commit;`,
    "postgres",
    "supabase_admin",
  );
  rolesCreated = true;
  sql(`update private.worker_hosts set database_login_role='${ownerLogin}' where worker_host_id='${instance.worker_host_id}';
    select private.register_worker_host(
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
  for (let n = 0; n < 60; n++) {
    if (
      sql(
        "select count(*) from pg_stat_activity where datname=current_database() and application_name='assignment_cleanup_race' and wait_event_type='Lock'",
      ).trim() === "1"
    )
      break;
    await new Promise((resolve) => setTimeout(resolve, 25));
    assert(n < 59, "cleanup must wait at the course gate");
  }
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
    sql(`drop role ${ownerLogin}; drop role ${otherLogin};`, "postgres", "supabase_admin");
}
