import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { sql } from "../supabase/tests/fixtures/project.mjs";
import {
  accessToken,
  installation,
} from "../../packages/range-evaluation-runner/src/chatgpt-profile.ts";
import { chatgptVault } from "../../packages/range-evaluation-runner/src/chatgpt-vault.ts";

// project.mjs rejects any non-disposable project and verifies the endpoint.
// The registrar's output directory lives on private tmpfs for this suite.
const credentials = process.env.AINIGMA_DEV_CREDENTIALS_DIR;
const home = mkdtempSync(join(credentials, "host-"));
const password = readFileSync(join(credentials, "api/password"), "utf8").trim();
assert(/^[0-9a-f]{64}$/.test(password));
const owner = sql("select user_id from private.range_operators where enabled;");
const binary = join(process.env.CARGO_TARGET_DIR, "debug", "ainigma-range-api");
Object.assign(process.env, {
  HOME: home,
  RANGE_API_BIN: binary,
  RANGE_CATALOG_OWNER: owner,
  RANGE_DATABASE_URL: `postgresql://ainigma_range_api_dev:${password}@127.0.0.1:58322/postgres`,
});
delete process.env.RANGE_CHATGPT_MIGRATE_OWNER;

await test("the trusted host imports once and rejects stale or foreign subscription writes", async () => {
  const vault = chatgptVault();
  const clientId = "oaiapp_fixture";
  const subject = "fixture";
  const profile = {
    hostId: "urn:uuid:" + randomUUID(),
    clientId,
    subject,
    credentials: {
      clientId,
      subject,
      accessToken: randomUUID(),
      refreshToken: randomUUID(),
      idToken: "a.b.c",
      expiresAt: Date.now() + 3_600_000,
      scopes: ["offline_access", "resource.invoke", "chatgpt.tokens.use.direct"],
    },
  };
  const first = JSON.stringify(profile);
  const dir = join(home, ".local/state/ainigma/chatgpt");
  const file = join(dir, "connection.json");
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  writeFileSync(file, first, { mode: 0o600, flag: "wx" });
  await assert.rejects(installation());
  assert(existsSync(file) && (await vault.read()) === null);
  process.env.RANGE_CHATGPT_MIGRATE_OWNER = owner;
  assert((await installation()).hostId === profile.hostId);
  delete process.env.RANGE_CHATGPT_MIGRATE_OWNER;
  assert(!existsSync(file));
  assert((await accessToken(AbortSignal.timeout(6000))) === profile.credentials.accessToken);
  profile.credentials.accessToken = randomUUID();
  await vault.write(first, JSON.stringify(profile));
  await assert.rejects(vault.write(first, first));
  assert((await accessToken(AbortSignal.timeout(6000))) === profile.credentials.accessToken);
  process.env.RANGE_CATALOG_OWNER = randomUUID();
  try {
    await assert.rejects(installation());
  } finally {
    process.env.RANGE_CATALOG_OWNER = owner;
  }
});

await test("compatible keys require private logging, explicit rotation and an unchanged destination", async () => {
  const file = join(home, "profiles.json");
  const configure = (base_url) =>
    writeFileSync(file, JSON.stringify({ owner, profiles: [{ id: "research", base_url }] }), {
      mode: 0o600,
    });
  const first = randomUUID();
  const replacement = randomUUID();
  function provision(key, rotate = false) {
    const result = spawnSync(
      "bash",
      ["infra/dev/range-host.sh", "vault-compatible", "research", ...(rotate ? ["--rotate"] : [])],
      {
        encoding: "utf8",
        timeout: 10_000,
        maxBuffer: 16_384,
        input: key + "\n",
        env: {
          PATH: process.env.PATH,
          RANGE_DATABASE_URL: process.env.RANGE_DATABASE_URL,
          RANGE_CATALOG_OWNER: owner,
          RANGE_COMPATIBLE_FILE: file,
          RANGE_API_BIN: binary,
        },
      },
    );
    assert(!result.error && result.status !== null && !result.stdout);
    assert(!result.stderr.includes(first) && !result.stderr.includes(replacement));
    return result.status === 0;
  }
  configure("https://models.example.org/v1");
  // Only the registrar may configure this superuser-only logging setting.
  function parameterLimit(value) {
    const result = spawnSync(
      "psql",
      [
        "-XqwAt",
        "-v",
        "ON_ERROR_STOP=1",
        "-h",
        "127.0.0.1",
        "-p",
        "58322",
        "-U",
        "supabase_admin",
        "-d",
        "postgres",
      ],
      {
        input: `alter role ainigma_range_api_dev set log_parameter_max_length = ${value};`,
        env: { PATH: process.env.PATH, PGPASSWORD: "postgres" },
        timeout: 5000,
      },
    );
    assert.equal(result.status, 0);
  }
  parameterLimit(-1);
  try {
    await assert.rejects(installation());
    assert(!provision(first));
  } finally {
    parameterLimit(0);
  }
  assert(!provision(first, true));
  assert(provision(first));
  assert(provision(first));
  assert(!provision(replacement));
  assert(provision(replacement, true));
  assert(provision(replacement));
  configure("https://other.example.org/v1");
  assert(!provision(replacement));
  assert(!provision(first, true));
});

await test("the provider records point to encrypted values in Vault", () => {
  assert.equal(
    sql(`
    select count(*) from private.range_provider_secrets p
    join vault.decrypted_secrets v on v.id = p.vault_secret_id
    where length(v.decrypted_secret) > 0 and strpos(v.secret, v.decrypted_secret) = 0;
  `),
    "2",
  );
});
