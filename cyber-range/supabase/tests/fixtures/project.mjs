import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { lstatSync, writeFileSync } from "node:fs";
import { basename } from "node:path";
import { pathToFileURL } from "node:url";
import { seedRangeOperator } from "../../../../supabase/tests/fixtures/range-auth.mjs";

const main = import.meta.url === pathToFileURL(process.argv[1]).href;
const local = main && process.argv[2] === "--local";
const dir = local ? "cyber-range" : process.env.AINIGMA_DEV_SUPABASE_DIR;
export const project = basename(dir);
if (local) {
  assert.ok(process.stdout.isTTY, "Provision the development operator in a private terminal");
} else {
  assert.match(project, /^range-test-[0-9a-f]{16}$/);
  assert.equal(dir, "/tmp/" + project);
  const info = lstatSync(dir);
  assert.ok(info.isDirectory() && info.uid === process.getuid() && !(info.mode & 0o077));
}
const status = JSON.parse(
  execFileSync("supabase", ["--workdir", dir, "status", "-o", "json"], {
    encoding: "utf8",
    timeout: 15_000,
  }),
);
assert.equal(status.API_URL, local ? "http://127.0.0.1:55321" : "http://127.0.0.1:58321");
const url = new URL(status.DB_URL);
assert.equal(url.host, local ? "127.0.0.1:55322" : "127.0.0.1:58322");
assert.equal(url.username, "postgres");
assert.equal(url.pathname, "/postgres");

export function sql(input, variables = {}) {
  const args = [
    "-XqAt",
    "-v",
    "ON_ERROR_STOP=1",
    "-h",
    url.hostname,
    "-p",
    url.port,
    "-U",
    url.username,
    "-d",
    "postgres",
  ];
  for (const [key, value] of Object.entries(variables)) {
    assert.match(key, /^[a-z_]+$/);
    args.push("-v", key + "=" + value);
  }
  return execFileSync("psql", args, {
    env: {
      PATH: process.env.PATH,
      PGCONNECT_TIMEOUT: "5",
      PGPASSWORD: decodeURIComponent(url.password),
    },
    input: "set statement_timeout = '10s'; set lock_timeout = '3s';\n" + input,
    encoding: "utf8",
    timeout: 15_000,
  }).trim();
}

if (main) {
  const operator = await seedRangeOperator({ status, sql }, "local-range");
  if (local) {
    console.log("Save these one-time development credentials in your password manager.");
    console.log("Email", operator.credentials.email);
    console.log("Password", operator.credentials.password);
    console.log("Authenticator setup key", operator.secret);
  } else {
    writeFileSync(dir + "/operator.json", JSON.stringify(operator), { mode: 0o600, flag: "wx" });
  }
}
