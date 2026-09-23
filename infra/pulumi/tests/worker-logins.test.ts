import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import test from "node:test";
import {
  createWorkerLogins,
  configuredWorkers,
  databaseTransport,
  validateLogins,
  workerConnectionLimit,
} from "../src/worker-logins.ts";
import { testWorkspace } from "./workspace.ts";

void test("worker configuration validates untrusted values before declaring resources", () => {
  const parse = (value: unknown) => configuredWorkers(value);
  const definitions = parse({
    ainigma_test: { profile: "github", passwordVersion: 1 },
  });
  const workers = definitions.map((worker) => ({
    ...worker,
    password: "x".repeat(32),
  }));
  const worker = workers[0];
  assert.ok(worker);
  assert.equal(worker.profile, "github");
  for (const value of [
    null,
    [],
    "github",
    { ainigma_test: { profile: "unknown" } },
    { ainigma_test: null },
    { ainigma_test: { profile: "github", passwordVersion: 0 } },
  ])
    assert.throws(() => parse(value), /workers|Workers|profile|passwordVersion/);
  for (const name of ["bad", "ainigma_Upper", "ainigma_x;sql", "ainigma_" + "x".repeat(56)])
    assert.throws(() => validateLogins([{ ...worker, name }], 10), /login names/);
  assert.throws(() => validateLogins([...workers, ...workers], 10), /unique/);
  for (const limit of [0, 101, 1.5, NaN])
    assert.throws(() => validateLogins(workers, limit), /connectionLimit/);
  for (const limit of [1, 100]) validateLogins(workers, limit);
});

void test("worker logins cover their database pools", () => {
  assert.equal(workerConnectionLimit("instance_worker", 10), 12);
  assert.equal(workerConnectionLimit("ingress", 10), 24);
  assert.equal(workerConnectionLimit("artifact_builder", 10), 10);
  assert.equal(workerConnectionLimit("github", 10), 10);
  assert.equal(workerConnectionLimit("publisher", 10), 10);
  assert.equal(workerConnectionLimit("ingress", 30), 30);
});

void test("TLS mode, host and certificate must form a valid transport", () => {
  assert.deepEqual(databaseTransport("db.internal"), {
    host: "db.internal",
    sslmode: "verify-full",
  });
  assert.equal(databaseTransport("db.internal", "verify-full", "/ca.pem").sslrootcert, "/ca.pem");
  for (const host of ["localhost", "127.0.0.1", "::1"])
    assert.equal(databaseTransport(host, "disable").sslmode, "disable");
  for (const [host, mode, cert] of [
    ["db.internal", "disable"],
    ["localhost", "require"],
    ["localhost", "disable", "/ca.pem"],
  ] as const)
    assert.throws(() => databaseTransport(host, mode, cert), /TLS/);
});

// Explicit opt-in; never use the operator's active Pulumi stack/backend.
void test(
  "Pulumi worker logins on disposable local Supabase",
  {
    skip: !process.env["WORKER_LOGIN_TEST_DATABASE_URL"],
    timeout: 180_000,
  },
  async (t) => {
    const databaseUrl = process.env["WORKER_LOGIN_TEST_DATABASE_URL"];
    assert.ok(databaseUrl);
    const url = new URL(databaseUrl);
    const db = {
      ...databaseTransport(url.hostname, "disable"),
      port: Number(url.port || 5432),
      database: url.pathname.slice(1),
      username: decodeURIComponent(url.username),
      password: decodeURIComponent(url.password),
    };
    const prefix = `ainigma_pulumi_${randomBytes(5).toString("hex")}`;
    const workers = (
      ["github", "instance_worker", "ingress", "artifact_builder", "publisher"] as const
    ).map((profile) => ({
      name: `${prefix}_${profile}`,
      profile,
      passwordVersion: 1,
      password: randomBytes(32).toString("hex"),
    }));
    const query = (statement: string, login = { name: db.username, password: db.password }) =>
      execFileSync(
        "psql",
        ["-XAtw", "--set=ON_ERROR_STOP=1", "--set=VERBOSITY=verbose", "-c", statement],
        {
          encoding: "utf8",
          stdio: ["ignore", "pipe", "pipe"],
          env: {
            ...process.env,
            LC_ALL: "C",
            PGHOST: db.host,
            PGPORT: String(db.port),
            PGDATABASE: db.database,
            PGUSER: login.name,
            PGPASSWORD: login.password,
            PGSSLMODE: "disable",
            PGCONNECT_TIMEOUT: "5",
          },
        },
      ).trim();
    const workspace = testWorkspace(t);
    // Register cleanup before creation. Each step is attempted even if another fails.
    for (const worker of workers)
      workspace.defer(() => query(`drop role if exists ${worker.name}`));
    workspace.defer(() => query(`drop schema if exists ${prefix} cascade`));
    const unprotect = () =>
      workspace.cli("state", "unprotect", "--all", "--yes", "--stack", "test");
    const stack = await workspace.createStack(
      "test",
      async () => ({ logins: createWorkerLogins(db, workers) }),
      unprotect,
    );

    await t.test("profiles have only intended authority", async () => {
      const result = await stack.up();
      const expectedCapabilities = {
        github: "ainigma_external_provisioning_worker",
        instance_worker: "ainigma_instance_worker",
        ingress: "ainigma_ingress",
        artifact_builder: "ainigma_artifact_builder",
        publisher: "ainigma_publisher",
      };
      for (const worker of workers) {
        assert.ok(!result.stdout.includes(worker.password), "password leaked to Pulumi output");
        assert.equal(query("select session_user", worker), worker.name);
        assert.equal(
          query(
            `select rolcanlogin and rolinherit and not rolsuper and not rolcreatedb and not rolcreaterole and not rolreplication and not rolbypassrls and rolconnlimit=${workerConnectionLimit(worker.profile, 10)} from pg_roles where rolname='${worker.name}'`,
          ),
          "t",
        );
        assert.equal(
          query(
            `select count(*)=1 and bool_and(roleid='${expectedCapabilities[worker.profile]}'::regrole and inherit_option and not set_option and not admin_option) from pg_auth_members where member='${worker.name}'::regrole`,
          ),
          "t",
        );
        for (const sql of [
          "set role ainigma_maintenance",
          `set role ${expectedCapabilities[worker.profile]}`,
          `create role ${prefix}_forbidden`,
        ])
          assert.throws(() => query(sql, worker), /42501:/);
        if (worker.profile === "publisher") {
          assert.equal(
            query(
              "select has_function_privilege(current_user, 'private.provision_live_course_offering(text,text,text,uuid,timestamp with time zone,timestamp with time zone,text,private.course_membership_verification,private.course_offering_status)', 'EXECUTE')",
              worker,
            ),
            "t",
          );
          assert.equal(
            query("select has_table_privilege(current_user, 'public.courses', 'INSERT')", worker),
            "f",
          );
          assert.equal(
            query(
              "select has_function_privilege(current_user, 'private.ensure_auth_user_profile(uuid)', 'EXECUTE')",
              worker,
            ),
            "f",
          );
        }
      }
    });
    await t.test("host RPCs resolve dedicated logins", async () => {
      const courseId = query("select id from public.courses order by offering_key limit 1");
      for (const worker of workers.filter(
        (worker) => worker.profile !== "github" && worker.profile !== "publisher",
      )) {
        const host = randomUUID();
        if (worker.profile === "ingress") {
          workspace.defer(() =>
            query(`delete from private.ingress_hosts where ingress_host_id='${host}'`),
          );
          query(
            `select private.register_ingress_host('${host}', '${worker.name}', '${prefix}', 620)`,
          );
          assert.equal(
            query(`select private.start_ingress_process('${randomUUID()}')`, worker),
            host,
          );
        } else {
          workspace.defer(() =>
            query(`delete from private.worker_hosts where worker_host_id='${host}'`),
          );
          const courseScope = worker.profile === "instance_worker" ? `'${courseId}'` : "null";
          query(
            `select private.register_worker_host('${host}', '${worker.name}', '${worker.profile}', '${prefix}', ${courseScope})`,
          );
          assert.equal(
            query(`select private.start_worker_process('${randomUUID()}')`, worker),
            host,
          );
        }
      }
    });
    const worker = workers[0];
    assert.ok(worker);
    await t.test("reapply and password rotation", async () => {
      await stack.up();
      const oldPassword = worker.password;
      assert.equal(query("select session_user", worker), worker.name);
      worker.password = randomBytes(32).toString("hex");
      const result = await stack.up();
      assert.ok(!result.stdout.includes(worker.password));
      // libpq startup failures are textual, unlike SQL errors after connection.
      assert.throws(
        () => query("select 1", { ...worker, password: oldPassword }),
        /password authentication failed/,
      );
      assert.equal(query("select session_user", worker), worker.name);
    });
    await t.test("preflight precedes password mutation", async () => {
      query(
        `create schema ${prefix}; create table ${prefix}.fixture (value integer); grant select (value) on ${prefix}.fixture to ${worker.name}`,
      );
      const workingPassword = worker.password;
      worker.password = randomBytes(32).toString("hex");
      try {
        await assert.rejects(stack.up(), /worker_login_has_unexpected_authority/);
        assert.equal(
          query("select session_user", {
            ...worker,
            password: workingPassword,
          }),
          worker.name,
        );
      } finally {
        worker.password = workingPassword;
        query(`revoke select (value) on ${prefix}.fixture from ${worker.name}`);
      }
      await stack.up();
    });
    await t.test("secret state, protection and retention", async () => {
      // exportStack() requests decrypted secrets; normal CLI export does not.
      const state = workspace.cli("stack", "export", "--stack", "test");
      for (const worker of workers) assert.ok(!state.includes(worker.password));
      await assert.rejects(stack.destroy(), /protect/);
      unprotect();
      await stack.destroy();
      for (const worker of workers)
        assert.equal(
          query(`select count(*) from pg_roles where rolname='${worker.name}'`),
          "1",
          "destroy must retain the login role",
        );
    });
  },
);
