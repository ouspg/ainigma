import { spawn, spawnSync } from "node:child_process";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { artifactStorageToken } from "../pulumi/src/worker-secret-files.ts";

const root = fileURLToPath(new URL("../..", import.meta.url));
const login = "ainigma_artifact_builder_local";
const hostId = "74000000-0000-4000-8000-000000000004";
const secretPrefix = "ainigma-local-artifact-builder";

function sqlLiteral(value) {
  return `'${value.replaceAll("'", "''")}'`;
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: root,
    encoding: "utf8",
    timeout: 20_000,
    ...options,
  });
  if (result.error || result.status !== 0) {
    throw new Error(
      `${command} failed: ${result.error?.message ?? result.stderr?.trim() ?? "unknown error"}`,
    );
  }
  return result.stdout.trim();
}

function localUrl(value, protocol, label) {
  const url = new URL(value);
  if (url.protocol !== protocol || !["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)) {
    throw new Error(`${label} must be a local ${protocol} URL`);
  }
  return url;
}

function localSupabase() {
  const raw = run(join(root, "node_modules/.bin/supabase"), ["status", "-o", "json"]);
  const status = JSON.parse(raw);
  const db = localUrl(status.DB_URL, "postgresql:", "Supabase DB_URL");
  const api = localUrl(status.API_URL, "http:", "Supabase API_URL");
  if (
    db.username !== "postgres" ||
    db.pathname !== "/postgres" ||
    typeof status.JWT_SECRET !== "string" ||
    status.JWT_SECRET.length < 32 ||
    typeof status.PUBLISHABLE_KEY !== "string" ||
    !status.PUBLISHABLE_KEY.startsWith("sb_publishable_")
  ) {
    throw new Error("Local Supabase status is missing the expected admin and Storage settings");
  }
  return { db, api, jwtSecret: status.JWT_SECRET, publishableKey: status.PUBLISHABLE_KEY };
}

function bootstrapSql() {
  const names = ["login-password", "flag-salt", "verifier-pepper"].map(
    (part) => `${secretPrefix}-${part}-v1`,
  );
  return `
begin;
set local lock_timeout = '5s';
set local statement_timeout = '15s';
set local search_path = pg_catalog;
select pg_advisory_xact_lock(74000000, 4);

do $bootstrap$
declare
  v_names text[] := array[${names.map(sqlLiteral).join(", ")}];
  v_secret_id uuid;
  v_count integer;
  v_password text;
  v_role pg_roles%rowtype;
begin
  for i in 1..array_length(v_names, 1) loop
    select count(*) into v_count from vault.secrets where name = v_names[i];
    if v_count > 1 then
      raise exception 'duplicate local artifact-builder Vault secret: %', v_names[i];
    elsif v_count = 0 then
      if to_regrole(${sqlLiteral(login)}) is not null then
        raise exception 'missing local artifact-builder Vault secret: %', v_names[i];
      end if;
      -- Only the placeholder may reach create_secret's initial heap insert.
      v_secret_id := vault.create_secret('pending', v_names[i], 'Local artifact-builder only', null);
      perform vault.update_secret(v_secret_id, encode(extensions.gen_random_bytes(32), 'hex'));
    end if;
  end loop;

  select decrypted_secret into strict v_password
  from vault.decrypted_secrets where name = ${sqlLiteral(names[0])};
  if v_password !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid local artifact-builder login secret';
  end if;

  select * into v_role from pg_roles where rolname = ${sqlLiteral(login)};
  if found then
    if not v_role.rolcanlogin or v_role.rolsuper or v_role.rolbypassrls
      or v_role.rolcreaterole or v_role.rolcreatedb or v_role.rolreplication
      or not exists (
        select 1 from pg_auth_members as membership
        join pg_roles as capability on capability.oid = membership.roleid
        where membership.member = v_role.oid
          and capability.rolname = 'ainigma_artifact_builder'
      )
      or exists (
        select 1 from pg_auth_members as membership
        join pg_roles as capability on capability.oid = membership.roleid
        where membership.member = v_role.oid
          and capability.rolname <> 'ainigma_artifact_builder'
      )
    then
      raise exception 'existing local artifact-builder login has unexpected privileges';
    end if;
  else
    begin
      execute format('create role %I login password %L', ${sqlLiteral(login)}, v_password);
    exception when others then
      raise exception 'could not create the local artifact-builder login';
    end;
  end if;
end
$bootstrap$;

grant ainigma_artifact_builder to ${login};
grant connect on database postgres to ${login};

do $maintenance$
declare
  v_can_set_role boolean;
begin
  select coalesce(bool_or(membership.set_option), false) into v_can_set_role
  from pg_auth_members as membership
    join pg_roles as member_role on member_role.oid = membership.member
    join pg_roles as capability on capability.oid = membership.roleid
    where member_role.rolname = 'postgres'
      and capability.rolname = 'ainigma_maintenance';
  perform set_config('ainigma_local.temporary_maintenance_grant',
    (not v_can_set_role)::text, true);
  if not v_can_set_role then
    if exists (
      select 1 from pg_auth_members as membership
      join pg_roles as member_role on member_role.oid = membership.member
      join pg_roles as capability on capability.oid = membership.roleid
      join pg_roles as grantor on grantor.oid = membership.grantor
      where member_role.rolname = 'postgres'
        and capability.rolname = 'ainigma_maintenance'
        and grantor.rolname = 'postgres'
    ) then
      raise exception 'local artifact-builder cannot change an existing postgres maintenance grant';
    end if;
    execute 'grant ainigma_maintenance to postgres with inherit false, set true';
  end if;
end
$maintenance$;

do $pepper_id$
begin
  perform set_config('ainigma_local.pepper_secret_id', (
    select id::text from vault.secrets
    where name = ${sqlLiteral(names[2])}
  ), true);
end
$pepper_id$;

set local role ainigma_maintenance;
do $registration$
begin
  perform private.register_task_verifier_pepper(
    current_setting('ainigma_local.pepper_secret_id')::uuid
  );
  perform private.register_worker_host(
    ${sqlLiteral(hostId)}::uuid, ${sqlLiteral(login)}::name,
    'artifact_builder', 'local-artifact-builder', null
  );
  perform private.register_worker_task_support(
    ${sqlLiteral(hostId)}::uuid, 'artifact'
  );
end
$registration$;
reset role;

do $maintenance$
begin
  if current_setting('ainigma_local.temporary_maintenance_grant')::boolean then
    execute 'revoke ainigma_maintenance from postgres granted by postgres';
  end if;
end
$maintenance$;

select json_build_object(
  'password', (
    select decrypted_secret from vault.decrypted_secrets
    where name = ${sqlLiteral(names[0])}
  ),
  'salt', (
    select decrypted_secret from vault.decrypted_secrets
    where name = ${sqlLiteral(names[1])}
  ),
  'pepper', (
    select pepper_key_id from private.task_verifier_peppers
    where vault_secret_id = current_setting('ainigma_local.pepper_secret_id')::uuid
      and status = 'active'
  )
);
commit;
`;
}

function registerWorker(db) {
  const output = run("psql", ["-X", "-qAt", "-v", "ON_ERROR_STOP=1"], {
    input: bootstrapSql(),
    env: {
      ...process.env,
      PGHOST: db.hostname,
      PGPORT: db.port,
      PGUSER: db.username,
      PGPASSWORD: db.password,
      PGDATABASE: "postgres",
      PGSSLMODE: "disable",
      PGCONNECT_TIMEOUT: "5",
    },
  });
  const credentials = JSON.parse(output);
  if (
    !/^[0-9a-f]{64}$/.test(credentials.password) ||
    !/^[0-9a-f]{64}$/.test(credentials.salt) ||
    !/^[0-9a-f-]{36}$/.test(credentials.pepper)
  ) {
    throw new Error("Local artifact-builder registration returned invalid credentials");
  }
  // Verify a restored password without silently changing a live login.
  run(
    "psql",
    ["-XqwAt", "-h", db.hostname, "-p", db.port, "-U", login, "-d", "postgres", "-c", ""],
    {
      env: { PATH: process.env.PATH, PGCONNECT_TIMEOUT: "5", PGPASSWORD: credentials.password },
    },
  );
  return credentials;
}

async function main() {
  const options = process.argv.slice(2);
  if (
    options.some((option) => !["--once", "--setup-only"].includes(option)) ||
    options.length > 1
  ) {
    throw new Error("Usage: vp run local:artifact-builder [--once | --setup-only]");
  }
  const supabase = localSupabase();
  const credentials = registerWorker(supabase.db);
  process.stdout.write("Local artifact-builder registered for artifact builds.\n");
  if (options.includes("--setup-only")) return;

  const workerDb = new URL(supabase.db);
  workerDb.username = login;
  workerDb.password = credentials.password;
  const env = {
    ...process.env,
    DATABASE_URL: workerDb.toString(),
    PEPPER_KEY_ID: credentials.pepper,
    FLAG_SALT: credentials.salt,
    SUPABASE_URL: supabase.api.origin,
    SUPABASE_PUBLISHABLE_KEY: supabase.publishableKey,
    AINIGMA_ARTIFACT_STORAGE_TOKEN: artifactStorageToken(supabase.jwtSecret, login),
    AINIGMA_PROJECT_ROOT: join(root, "track-builds/software-hardware-security"),
    AINIGMA_TRACK_CONTRACT: join(root, "tracks/software-hardware-security/track.toml"),
  };
  if (options.includes("--once")) env.AINIGMA_ARTIFACT_BUILDER_ONCE = "1";
  else delete env.AINIGMA_ARTIFACT_BUILDER_ONCE;

  process.stdout.write("Starting the local Rust artifact-builder worker.\n");
  const worker = spawn("cargo", ["run", "-p", "ainigma-artifact-builder"], {
    cwd: root,
    env,
    stdio: "inherit",
  });
  const result = await new Promise((resolve, reject) => {
    worker.once("error", reject);
    worker.once("exit", (code, signal) => resolve({ code, signal }));
  });
  if (result.signal) process.kill(process.pid, result.signal);
  process.exitCode = result.code ?? 1;
}

main().catch((error) => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
});
