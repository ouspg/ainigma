// Plumbing shared by the JavaScript harnesses: commands, psql inside the local
// database container, disposable database clones, and SQL loading.
import assert from "node:assert/strict";
import { execFile, spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const here = dirname(fileURLToPath(import.meta.url));
export const engine = process.env.SUPABASE_CONTAINER_ENGINE ?? "podman";
export const container = process.env.SUPABASE_DB_CONTAINER || "supabase_db_supabase";
const maxBuffer = 128 * 1024 * 1024;

/** A command's stdout; a non-zero exit throws with its stderr. */
export function run(command, args, input = "", options = {}) {
  const result = spawnSync(command, args, { input, encoding: "utf8", maxBuffer, ...options });
  if (result.status !== 0) throw new Error(result.stderr || result.stdout || `${command} failed`);
  return result.stdout;
}

/**
 * Container engine arguments for psql in the database container. A password means a
 * LOGIN role, which must connect over TCP; other roles use the local socket.
 */
export function psqlCommand(database = "postgres", user = "postgres", password) {
  const login = password ? ["-e", `PGPASSWORD=${password}`] : [];
  const tcp = password ? ["-h", "127.0.0.1"] : [];
  return [
    "exec",
    "-i",
    ...login,
    container,
    "psql",
    ...tcp,
    "-X",
    "-qAt",
    "-U",
    user,
    "-d",
    database,
    "-v",
    "ON_ERROR_STOP=1",
  ];
}

export const psql = (sql, database, user, password) =>
  run(engine, psqlCommand(database, user, password), sql);

/** As psql, without blocking, so several sessions can run at once. */
export async function psqlAsync(sql, database, user, password) {
  const child = promisify(execFile)(engine, psqlCommand(database, user, password), { maxBuffer });
  child.child.stdin.end(sql);
  return (await child).stdout;
}

/**
 * A disposable copy of the local database, so a harness never writes to the
 * development data. `drop()` removes it; a failed copy removes itself.
 */
export function cloneDatabase(name) {
  const admin = (sql, database) => psql(sql, database, "supabase_admin");
  admin(`create database ${name};`);
  const drop = () => admin(`drop database ${name} with (force);`);
  try {
    // The test toolkit creates its schema as postgres, as it does locally.
    admin(`grant create on database ${name} to postgres;`);
    const dump = run(engine, [
      "exec",
      "-i",
      container,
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
    admin(dump, name);
  } catch (error) {
    drop();
    throw error;
  }
  return { name, drop };
}

// A committed script leaves the toolkit's transaction-local schema behind, so
// it is dropped before the commit; the next script can then load the toolkit.
const dropToolkit = "drop schema t cascade;\n";

/** A SQL file with every `\ir` include inlined, relative to the including file. */
export function sqlWithIncludes(path) {
  const file = resolve(here, path);
  return readFileSync(file, "utf8").replace(/^\\ir (\S+)$/gm, (_line, include) =>
    sqlWithIncludes(resolve(dirname(file), include)),
  );
}

/**
 * The part of a suite before `marker`, committed. A suite normally rolls back;
 * a harness uses its setup as real state in its own disposable database.
 */
export function committedPrefix(path, marker) {
  const sql = sqlWithIncludes(path);
  const boundary = sql.indexOf(marker);
  assert(boundary > 0, `${path} must contain the marker ${marker}`);
  return `${sql.slice(0, boundary)}\n${dropToolkit}commit;\n`;
}

/** A fixture script that ends in `commit;`, with the toolkit dropped first. */
export function committedScript(path) {
  const sql = sqlWithIncludes(path).trimEnd();
  assert(sql.endsWith("commit;"), `${path} must end with commit;`);
  return `${sql.slice(0, -"commit;".length)}${dropToolkit}commit;\n`;
}
