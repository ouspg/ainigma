// Run manually: vp run supabase:test:concurrency
// Clones the local database into a disposable database in the same container;
// never resets or writes application data in the development database.
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { cloneDatabase, committedPrefix, psql, psqlCommand } from "./harness.mjs";

const database = `ainigma_assignment_concurrency_${process.pid}`;
const ownerLogin = `assignment_owner_test_${process.pid}`;
const otherLogin = `assignment_other_test_${process.pid}`;
const ingressLogin = `assignment_ingress_test_${process.pid}`;
const password = randomUUID();
const logins = new Set([ownerLogin, otherLogin, ingressLogin]);
const sql = (query, db = database, user = "postgres") =>
  psql(query, db, user, logins.has(user) ? password : undefined);
function connection(query, user = "postgres") {
  const child = spawn(
    "docker",
    psqlCommand(database, user, logins.has(user) ? password : undefined),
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
  throw new Error(`${applicationName} must wait for a lock`);
}
const testPersonas = JSON.parse(
  readFileSync(new URL("../dev-personas.json", import.meta.url), "utf8"),
);
const participantAuthUserId = testPersonas.find(
  (persona) => persona.key === "memberCourseA",
)?.userId;
assert(participantAuthUserId, "memberCourseA development persona must exist");
const participant = `set local role authenticated; select set_config('request.jwt.claim.sub', '${participantAuthUserId}', true);`;
let clone;
let rolesCreated = false;
const sessions = [];
try {
  clone = cloneDatabase(database);
  const setup = sql(
    committedPrefix("./18_assignment_worker_delivery.test.sql", "-- CONCURRENCY_INSTANCE_READY"),
  );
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
  sql(
    `update private.worker_hosts set database_login_role='${ownerLogin}' where worker_host_id='${instance.worker_host_id}';`,
  );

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
    select private.ensure_challenge_ticket('${instance.profile_id}');
    update private.assignment_instance_capacity set max_lifetime_seconds=2700, max_absolute_lifetime_seconds=7200;
    update private.assignment_instances set expires_at=clock_timestamp()+interval '4 minutes'
    where instance_id='${instance.instance_id}';`);
  sql(`select private.start_ingress_process('${ingressProcess}');`, database, ingressLogin);
  const digest = sql(`select encode(token_digest, 'hex') from private.challenge_tickets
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
    JSON.parse(
      sql(`select to_json(expires_at) from private.assignment_instances
    where instance_id='${instance.instance_id}'`),
    );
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
  const renewalSql = (
    generation,
    input = 0,
  ) => `select row_to_json(r) from private.renew_challenge_sessions(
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
  const expiryControl =
    sql(`select control_operation_id from private.assignment_instance_control_operations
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

  const groupId = sql(
    `select assignment_group_id from private.assignments where id='${instance.assignment_id}'`,
  ).trim();
  const submissionDeadline = sql(
    `select submission_deadline::text from private.assignment_groups where id='${groupId}'`,
  ).trim();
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
  sql(
    `update private.assignment_groups set submission_deadline='${submissionDeadline}' where id='${groupId}';`,
  );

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
  const stopping = connection(`begin; ${participant}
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
  console.log(
    "PASS: restricted relay renewals extend labs once, respect caps and never revive cleanup",
  );

  // Session ownership through the real relay logins: only the relays a session
  // belongs to may renew or close it, and closing waits for both sides.
  const admit = (sessionId) =>
    JSON.parse(
      sql(
        `select row_to_json(r) from private.admit_challenge_connection(
        decode('${digest}', 'hex'), '${sessionId}', '${ingressProcess}') r;`,
        database,
        ingressLogin,
      ),
    );
  const claimSession = (sessionId) =>
    JSON.parse(
      sql(
        `select row_to_json(r) from private.claim_worker_challenge_session(
        '${sessionId}', '${processGeneration}') r;`,
        database,
        ownerLogin,
      ),
    );
  const renewSession = (sessionId, generation, user, input = 0) =>
    JSON.parse(
      sql(
        `select row_to_json(r) from private.renew_challenge_sessions('${generation}',
        '[{"session_id":"${sessionId}","input_bytes":${input},"output_bytes":0}]'::jsonb) r;`,
        database,
        user,
      ),
    );
  const closeSession = (sessionId, generation, user, input = 0) =>
    sql(
      `select state from private.close_challenge_sessions('${generation}',
      '[{"session_id":"${sessionId}","input_bytes":${input},"output_bytes":0,
        "outcome":"relay_closed","reason":"the test closed the connection"}]'::jsonb);`,
      database,
      user,
    ).trim();
  const sessionState = (sessionId) =>
    sql(
      `select state from private.challenge_ingress_sessions where session_id='${sessionId}'`,
    ).trim();
  // Each admission starts from a full bucket; rate limiting has its own tests.
  const refillAdmissions = () =>
    sql(
      `delete from private.assignment_ingress_accounting where profile_id='${instance.profile_id}';`,
    );
  setRemaining("20 minutes");

  refillAdmissions();
  const owned = randomUUID();
  assert(admit(owned).admitted);
  assert.equal(
    renewSession(owned, processGeneration, ownerLogin).result_code,
    "session_owner_mismatch",
    "a worker cannot renew a session it has not claimed",
  );
  assert.equal(
    sessionState(owned),
    "reserved",
    "an unclaimed reservation survives a worker's renewal attempt",
  );
  assert(claimSession(owned).claimed);
  assert(renewSession(owned, ingressProcess, ingressLogin, 10).renewed);
  const missing = randomUUID();
  const report = (sessionId, input) =>
    `{"session_id":"${sessionId}","input_bytes":${input},"output_bytes":0}`;
  assert.deepEqual(
    sql(
      `select session_id || '=' || result_code from private.renew_challenge_sessions(
      '${ingressProcess}', '[${report(owned, 10)}, ${report(missing, 0)}]'::jsonb);`,
      database,
      ingressLogin,
    )
      .trim()
      .split("\n")
      .sort(),
    [`${missing}=session_not_found`, `${owned}=renewed`].sort(),
    "a renewal batch answers for each of its sessions",
  );
  assert.throws(
    () =>
      sql(
        `select * from private.renew_challenge_sessions('${ingressProcess}',
        '[${report(owned, 20)}, ${report("not-a-session", 0)}]'::jsonb);`,
        database,
        ingressLogin,
      ),
    /invalid_challenge_renewal_report/,
    "one malformed report rejects the whole renewal batch",
  );
  assert.throws(
    () =>
      sql(
        `select * from private.close_challenge_sessions('${ingressProcess}',
        '[{"session_id":"${owned}","input_bytes":20,"output_bytes":0,
          "outcome":" padded","reason":"the test closed the connection"}]'::jsonb);`,
        database,
        ingressLogin,
      ),
    /invalid_challenge_closure_report/,
    "a malformed closure report changes nothing",
  );
  assert.equal(
    sql(`select ingress_input_bytes from private.challenge_ingress_sessions
      where session_id='${owned}'`).trim(),
    "10",
    "rejected batches leave the session's counters unchanged",
  );
  assert.throws(
    () => closeSession(owned, ingressProcess, ingressLogin, 5),
    /invalid_challenge_cumulative_counters/,
    "a relay cannot report fewer bytes than it already has",
  );
  assert.throws(
    () => closeSession(owned, randomUUID(), ingressLogin, 10),
    /relay_process_fenced/,
    "a replaced ingress process cannot close sessions",
  );
  assert.equal(
    closeSession(owned, ingressProcess, ingressLogin, 10),
    "closing",
    "a session waits in closing while its worker relay may still report",
  );
  assert.equal(
    closeSession(owned, processGeneration, ownerLogin),
    "closed",
    "a session closes once both relays have closed it",
  );

  refillAdmissions();
  const abandoned = randomUUID();
  assert(admit(abandoned).admitted);
  assert.equal(
    closeSession(abandoned, ingressProcess, ingressLogin),
    "closed",
    "a reservation closed before any worker claimed it closes at once",
  );
  assert.equal(
    claimSession(abandoned).result_code,
    "session_not_claimable",
    "a closed reservation cannot be claimed",
  );
  console.log("PASS: only a session's own relays renew and close it");

  // A session lasts its policy length; the deadline is enforced live. No
  // connection is admitted after it, the lab never outlives it, and renewals
  // stop once it passes. A personal extension, even one granted mid-session,
  // therefore reaches a running session without a reconnect.
  refillAdmissions();
  sql(`update private.assignment_groups set submission_deadline=clock_timestamp()-interval '1 minute'
    where id='${groupId}';`);
  const late = randomUUID();
  assert.equal(
    admit(late).result_code,
    "access_closed",
    "no connection is admitted after the deadline",
  );
  sql(`insert into private.assignment_group_participant_extensions
    (assignment_group_id, offering_id, profile_id, extended_until)
    values ('${groupId}', '${instance.offering_id}', '${instance.profile_id}', clock_timestamp()+interval '3 minutes');`);
  const personalDeadline = Date.parse(
    JSON.parse(
      sql(`select to_json(extended_until) from private.assignment_group_participant_extensions
      where assignment_group_id='${groupId}' and profile_id='${instance.profile_id}'`),
    ),
  );
  const extendedAdmission = admit(late);
  assert(
    extendedAdmission.admitted,
    "a personal extension admits the participant after the deadline",
  );
  assert.equal(
    sql(`select session.hard_deadline_at
        = session.admitted_at + make_interval(secs => policy.session_duration_seconds)
      from private.challenge_ingress_sessions as session
      join private.assignment_ingress_policies as policy
        on policy.assignment_id = session.assignment_id and policy.revision = session.policy_revision
      where session.session_id = '${late}'`).trim(),
    "t",
    "a session admitted near the deadline keeps its full length",
  );
  assert(claimSession(late).claimed);
  setRemaining("2 minutes");
  assert(renewSession(late, processGeneration, ownerLogin).renewed);
  assert.equal(
    Date.parse(expiry()),
    personalDeadline,
    "the lab is extended only up to the participant's own deadline",
  );
  sql(`update private.assignment_group_participant_extensions set extended_until=clock_timestamp()+interval '10 minutes'
    where assignment_group_id='${groupId}' and profile_id='${instance.profile_id}';`);
  const laterDeadline = Date.parse(
    JSON.parse(
      sql(`select to_json(extended_until) from private.assignment_group_participant_extensions
      where assignment_group_id='${groupId}' and profile_id='${instance.profile_id}'`),
    ),
  );
  const afterExtension = renewSession(late, processGeneration, ownerLogin);
  assert(afterExtension.renewed, "a running session survives a mid-session extension");
  assert.equal(
    Date.parse(expiry()),
    laterDeadline,
    "the next lab extension follows the extended deadline",
  );
  assert.equal(
    afterExtension.hard_deadline_at,
    extendedAdmission.hard_deadline_at,
    "the running session keeps its full length across the extension",
  );
  sql(`update private.assignment_group_participant_extensions set extended_until=clock_timestamp()-interval '1 second'
    where assignment_group_id='${groupId}' and profile_id='${instance.profile_id}';`);
  assert.equal(
    renewSession(late, processGeneration, ownerLogin).result_code,
    "authorization_expired",
    "a live session ends once the participant's deadline passes",
  );
  assert.equal(sessionState(late), "closing");
  sql(`delete from private.challenge_ingress_sessions where session_id in ('${owned}', '${abandoned}', '${late}');
    delete from private.assignment_group_participant_extensions
    where assignment_group_id='${groupId}' and profile_id='${instance.profile_id}';
    update private.assignment_groups set submission_deadline='${submissionDeadline}' where id='${groupId}';
    update private.assignment_instances set state='ready', expires_at='${instance.expires_at}'
    where instance_id='${instance.instance_id}';`);
  refillAdmissions();
  console.log(
    "PASS: deadlines bound admission and labs live, and extensions reach running sessions",
  );

  // Hold the participant and participant-state locks at the precise ordering boundary.
  // Without the participant lock first, restart can take generation then wait on
  // state while submission waits on generation.
  const first = connection(`begin;
    select private.lock_participant('${instance.offering_id}', '${instance.profile_id}');
    select 1 from private.assignment_participant_states where profile_id='${instance.profile_id}'
      and assignment_id='${instance.assignment_id}' for update;
    \\echo state-held
  `);
  sessions.push(first);
  await first.marker("state-held");
  const second = connection(`set application_name='assignment_restart_race'; begin; ${participant}
    select public.request_assignment_instance_restart('${instance.instance_id}', 'concurrent-restart'); commit;
  `);
  sessions.push(second);
  second.child.stdin.end();
  await waitForLock("assignment_restart_race");
  first.child.stdin.end(
    `${participant} select public.submit_assignment_answer('${instance.assignment_id}', 'wrong', 'concurrent-answer'); commit;\n`,
  );
  await Promise.all([first.done, second.done]);
  console.log("PASS: simultaneous submission/restart serialize without deadlock");

  const otherHost = randomUUID();
  const otherProcess = randomUUID();
  sql(`select private.register_worker_host(
      '${otherHost}',
      '${otherLogin}',
      'instance_worker',
      'other-test-host',
      '${instance.offering_id}'
    );`);
  sql(`select private.start_worker_process('${otherProcess}');`, database, otherLogin);
  const control = sql(
    `select control_operation_id from private.assignment_instance_control_operations where instance_id='${instance.instance_id}' and status='queued'`,
  ).trim();
  assert.equal(
    sql(
      `select count(*) from private.claim_next_assignment_work('${otherProcess}','cleanup_instance');`,
      database,
      otherLogin,
    ).trim(),
    "0",
  );
  assert.throws(
    () =>
      sql(
        `select private.claim_assignment_instance_cleanup('${control}', '${otherProcess}');`,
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
    select private.lock_participant('${instance.offering_id}', '${instance.profile_id}');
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

  // Lock order (24_assignment_operations): participants in one offering work in
  // parallel, while one participant's work, and course-wide changes, wait in turn.
  // memberCourseA replays an existing request, so holding it changes nothing.
  const personaId = (key) => {
    const id = testPersonas.find((persona) => persona.key === key)?.userId;
    assert(id, `${key} development persona must exist`);
    return id;
  };
  const actingAs = (key) =>
    `set local role authenticated; select set_config('request.jwt.claim.sub', '${personaId(key)}', true);`;
  const profileOf = (key) =>
    sql(
      `select profile_id from private.auth_user_links where auth_user_id='${personaId(key)}'`,
    ).trim();
  const otherParticipant = actingAs("multiCourseParticipant");
  const otherProfile = profileOf("multiCourseParticipant");
  const versionOf = (key) =>
    sql(`select assignment.id || ' ' || version.assignment_version
      from private.assignments as assignment
      join private.assignment_versions as version on version.id = assignment.assignment_version_id
      where assignment.offering_id='${instance.offering_id}' and assignment.assignment_key='${key}'`)
      .trim()
      .split(" ");
  const request = (key, idempotencyKey) => {
    const [assignmentId, version] = versionOf(key);
    return `select public.request_assignment_generation('${assignmentId}', '${version}', '${idempotencyKey}');`;
  };
  const replay = request("delivery-download", "delivery-download-only");
  const timesOut = (query, description) =>
    assert.throws(() => sql(`set lock_timeout = '300ms'; ${query}`), /lock timeout/, description);
  const offering = sql(`select route_key || ' ' || enrollment_mode from public.offerings
    where id='${instance.offering_id}'`)
    .trim()
    .split(" ");

  const participantWork = connection(`begin; ${participant} ${replay} \\echo participant-held\n`);
  sessions.push(participantWork);
  await participantWork.marker("participant-held");
  sql(
    `set lock_timeout = '2s'; begin; ${otherParticipant} ${request("delivery-static", "parallel-participant")} commit;`,
  );
  timesOut(
    `begin; ${participant} ${replay} commit;`,
    "one participant's work runs one transaction at a time",
  );
  timesOut(
    `begin; ${actingAs("instructor")}
    select public.set_offering_enrollment_mode('${offering[0]}', '${offering[1]}'); commit;`,
    "a course-wide change waits for participant work in flight",
  );
  participantWork.child.stdin.end("commit;\n");
  await participantWork.done;
  console.log(
    "PASS: participants in one offering work in parallel; their own work and offering changes wait",
  );

  // A participant's work that waits behind a membership change sees it once it runs.
  const membership = (status) =>
    `select private.transition_offering_membership('${instance.offering_id}', '${otherProfile}',
      'participant', '${status}', '${profileOf("instructor")}', 'concurrency test ${status}');`;
  const suspension = connection(`begin; ${membership("suspended")} \\echo suspended\n`);
  sessions.push(suspension);
  await suspension.marker("suspended");
  const suspendedWork = connection(`set application_name='suspended_participant_work'; begin;
    ${otherParticipant} ${request("delivery-other", "after-suspension")} commit;`);
  sessions.push(suspendedWork);
  suspendedWork.child.stdin.end();
  await waitForLock("suspended_participant_work");
  suspension.child.stdin.end("commit;\n");
  await suspension.done;
  await assert.rejects(suspendedWork.done, /assignment_not_found/);
  console.log("PASS: participant work that waits behind a membership change sees it");

  // A revocation waits for the participant's work in flight, then ends what it
  // created: here a lab generation that is still pending.
  sql(membership("active"));
  const inFlight =
    connection(`begin; ${otherParticipant} ${request("delivery-other-instance", "before-revocation")}
    \\echo work-held\n`);
  sessions.push(inFlight);
  await inFlight.marker("work-held");
  const revocation = connection(`set application_name='membership_revocation'; begin;
    ${membership("revoked")} commit;`);
  sessions.push(revocation);
  revocation.child.stdin.end();
  await waitForLock("membership_revocation");
  inFlight.child.stdin.end("commit;\n");
  await Promise.all([inFlight.done, revocation.done]);
  assert.equal(
    sql(`select status from private.assignment_generations
      where profile_id='${otherProfile}' and request_idempotency_key='before-revocation'`).trim(),
    "cancelled",
    "a revocation ends the work committed while it waited",
  );
  console.log("PASS: a revocation waits for participant work in flight, then ends it");
} finally {
  for (const session of sessions) {
    if (session.child.exitCode === null) session.child.kill();
  }
  clone?.drop();
  if (rolesCreated)
    sql(
      `drop role ${ownerLogin}; drop role ${otherLogin}; drop role ${ingressLogin};`,
      "postgres",
      "supabase_admin",
    );
}
