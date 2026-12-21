import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { chmodSync, lstatSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { seedRangeOperator } from "./range-auth.mjs";

const main = import.meta.url === pathToFileURL(process.argv[1]).href;
const local = main && process.argv[2] === "--local";
const dir = local ? "cyber-range" : process.env.AINIGMA_DEV_SUPABASE_DIR;
const localCredentials = fileURLToPath(
  new URL("../../../../.ainigma/range-operator.json", import.meta.url),
);
export const project = basename(dir);
const preview = /^range-preview-[0-9a-f]{16}$/.test(project);
if (!local) {
  assert.match(project, /^range-(?:test|preview)-[0-9a-f]{16}$/);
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
const portPrefix = local ? "5532" : preview ? "5932" : "5832";
assert.equal(status.API_URL, "http://127.0.0.1:" + portPrefix + "1");
const url = new URL(status.DB_URL);
assert.equal(url.host, "127.0.0.1:" + portPrefix + "2");
assert.equal(url.username, "postgres");
assert.equal(url.pathname, "/postgres");

export function sql(
  input,
  variables = {},
  login = {
    user: url.username,
    password: decodeURIComponent(url.password),
  },
) {
  const args = [
    "-XqAt",
    "-v",
    "ON_ERROR_STOP=1",
    "-h",
    url.hostname,
    "-p",
    url.port,
    "-U",
    login.user,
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
      PGPASSWORD: login.password,
    },
    input: "set statement_timeout = '10s'; set lock_timeout = '3s';\n" + input,
    encoding: "utf8",
    timeout: 15_000,
  }).trim();
}

function readLocalCredentials() {
  try {
    return JSON.parse(readFileSync(localCredentials, "utf8"));
  } catch {
    return undefined;
  }
}

function writeLocalCredentials(operator) {
  mkdirSync(dirname(localCredentials), { recursive: true, mode: 0o700 });
  chmodSync(dirname(localCredentials), 0o700);
  writeFileSync(localCredentials, JSON.stringify(operator), { mode: 0o600 });
  chmodSync(localCredentials, 0o600);
}

if (main) {
  const operator = await seedRangeOperator({ status, sql }, "local-range", {
    saved: local ? readLocalCredentials() : undefined,
    replaceExisting: local,
  });
  if (local) {
    writeLocalCredentials(operator);
    console.log("Development operator credentials (cached in .ainigma/range-operator.json):");
    console.log("Email", operator.credentials.email);
    console.log("Password", operator.credentials.password);
    console.log("Authenticator setup key", operator.secret);
  } else {
    writeFileSync(dir + "/operator.json", JSON.stringify(operator), { mode: 0o600, flag: "wx" });
    if (preview || ["e2e", "vault", "packaged"].includes(process.argv[2])) {
      const peer = await seedRangeOperator({ status, sql }, "local-range", {
        account: { email: "peer@local.ainigma" },
        displayName: "Peer Operator",
      });
      writeFileSync(dir + "/peer.json", JSON.stringify(peer), { mode: 0o600, flag: "wx" });
    }
  }
}
