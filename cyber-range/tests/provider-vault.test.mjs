import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { sql } from "../supabase/tests/fixtures/project.mjs";
import { once } from "node:events";
import { setTimeout as sleep } from "node:timers/promises";
import { totp } from "../../supabase/tests/fixtures/totp.mjs";
import {
  apiWith,
  assertPublic,
  loginOperator,
  readAccount,
  rejectApi,
  waitFor,
} from "./e2e/range-http.mjs";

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

function migrate(operator, confirmed = true) {
  const result = spawnSync(binary, ["migrate-chatgpt"], {
    env: {
      HOME: home,
      RANGE_DATABASE_URL: process.env.RANGE_DATABASE_URL,
      RANGE_CATALOG_OWNER: operator,
      ...(confirmed ? { RANGE_CHATGPT_MIGRATE_OWNER: operator } : {}),
    },
    encoding: "utf8",
    timeout: 10000,
  });
  assert(!result.error && result.status !== null && !result.stdout);
  assert(!result.stderr.includes("hostId"));
  return result.status === 0;
}

const dir = join(home, ".local/state/ainigma/chatgpt");
const file = join(dir, "connection.json");
const profile = JSON.stringify({ hostId: "urn:uuid:" + randomUUID(), clientId: "oaiapp_fixture" });
await test("Ainigma migration verifies owner and durable Vault contents before removing the old file", () => {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const put = (value) => writeFileSync(file, value, { mode: 0o600, flag: "wx" });
  put(profile);
  assert(!migrate(owner, false));
  assert(!migrate(randomUUID()));
  assert(existsSync(file));
  assert.equal(sql("select count(*) from private.range_provider_secrets"), "0");
  assert(migrate(owner));
  assert(!existsSync(file));
  put(profile);
  assert(migrate(owner));
  assert(!existsSync(file));
  put(JSON.stringify({ hostId: "urn:uuid:" + randomUUID() }));
  assert(!migrate(owner));
  assert(existsSync(file));
  const result = spawnSync(binary, ["plan"], {
    input: JSON.stringify({ action: "prepare_codex", model: "fixture" }),
    encoding: "utf8",
    timeout: 10000,
  });
  assert(result.status === 0 && result.stdout === '{"error":"sign_in_required"}');
});

await test("one Rust API enforces operator login and CSRF, validates imports and issues single-use browser continuations", async (t) => {
  const server = spawn(binary, [], {
    stdio: "ignore",
    env: Object.fromEntries(
      [
        "RANGE_UI_DIR",
        "RANGE_CATALOG_OWNER",
        "RANGE_DATABASE_URL",
        "RANGE_ORIGIN",
        "RANGE_LISTEN",
        "RANGE_SUPABASE_URL",
        "RANGE_PUBLISHABLE_KEY",
      ].map((key) => [key, process.env[key]]),
    ),
  });
  const exit = once(server, "exit");
  try {
    let ready = false;
    for (let i = 0; i < 80; i++) {
      const reply = await fetch(process.env.RANGE_ORIGIN + "/v1/session", {
        signal: AbortSignal.timeout(1000),
      }).catch(() => undefined);
      if (reply?.status === 401) {
        ready = true;
        break;
      }
      if (server.exitCode !== null) break;
      await sleep(100);
    }
    assert(ready && server.exitCode === null);
    await apiWith()("catalog", undefined, 401);
    const { call, headers, session, sessionId } = await loginOperator();
    if (process.env.RANGE_TEST_SHORT_JWT === "1") {
      const refreshCookie = () =>
        headers.cookie.split("; ").find((cookie) => cookie.startsWith("__Host-range_refresh="));
      const originalCookie = refreshCookie();
      await waitFor(
        async () => {
          const current = await call("session");
          assert.equal(current.user_id, session.user_id);
          return refreshCookie() !== originalCookie;
        },
        "Supabase session renewal",
        5000,
      );
    }
    const catalog = await call("catalog");
    assertPublic(catalog);
    assert(catalog.managed);
    assert.equal(catalog.providers[0].status, "sign_in_required");
    assert.deepEqual(
      catalog.harnesses.map((h) => h.id),
      ["ainigma-acp-v2", "codex"],
    );
    const route = "catalog/connection";
    await apiWith({ cookie: headers.cookie, origin: headers.origin })(
      route,
      { action: "connect" },
      403,
    );
    await call(
      route,
      {
        action: "import",
        auth: {
          auth_mode: "chatgpt",
          OPENAI_API_KEY: null,
          tokens: {
            id_token: "x.y.z",
            access_token: "x.y.z",
            refresh_token: "fixture",
            oauth_provenance: { issuer: "https://wrong.invalid", client_id: "oaiapp_fixture" },
            account_id: "fixture",
          },
          last_refresh: "2026-12-15T12:34:56.123456Z",
        },
      },
      400,
    );
    assert.equal((await call("catalog")).providers[0].status, "sign_in_required");
    const { continue_url } = await call(route, { action: "connect" });
    assert.match(continue_url, /^http:\/\/127\.0\.0\.1:[0-9]+\/connect\/[0-9a-f]{64}$/);
    const open = () =>
      fetch(continue_url, { redirect: "manual", signal: AbortSignal.timeout(3000) });
    const start = await open();
    assert.equal(start.status, 303);
    const authorization = new URL(start.headers.get("location"));
    assert.equal(authorization.origin, "https://auth.openai.com");
    assert.equal(authorization.searchParams.get("code_challenge_method"), "S256");
    assert.notEqual((await open()).status, 303);
    await call(route, { action: "refresh" });
    await call(route, { action: "disconnect" });
    await t.test(
      "a signed submission reaches the same Vault profile and rejects stale writes",
      () => {
        const signed = spawnSync(
          process.env.RANGE_VAULT_TEST_BIN,
          [
            "--ignored",
            "--exact",
            "subscription::oauth::tests::signed_submission_round_trips_in_vault",
          ],
          {
            encoding: "utf8",
            timeout: 15000,
            input: sessionId,
            env: { RANGE_DATABASE_URL: process.env.RANGE_DATABASE_URL, RANGE_CATALOG_OWNER: owner },
          },
        );
        assert(
          signed.status === 0 && signed.stdout.includes("1 passed"),
          "signed Vault round trip failed",
        );
      },
    );
    const preLogout = apiWith({ ...headers });
    await call("logout", {});
    assert.equal(
      sql("select count(*) from auth.sessions where id = :'session'::uuid", { session: sessionId }),
      "0",
    );
    await rejectApi(preLogout, "session", undefined, 401, "unauthorized");
    await call(route, { action: "connect" }, 401);
    await t.test(
      "the built operator console exposes both sign-in choices and clears pasted material",
      checkConsole,
    );
  } finally {
    server.kill("SIGTERM");
    await exit;
  }
});

async function checkConsole() {
  const { chromium } = await import(process.env.RANGE_PLAYWRIGHT);
  const browser = await chromium.launch({
    executablePath: process.env.RANGE_CHROMIUM,
    headless: true,
    chromiumSandbox: true,
    timeout: 15000,
    env: { HOME: home, PATH: process.env.PATH, FONTCONFIG_FILE: process.env.RANGE_BROWSER_FONTS },
  });
  try {
    const { credentials, secret } = await readAccount();
    const page = await browser.newPage({ serviceWorkers: "block" });
    page.setDefaultTimeout(7500);
    const origin = process.env.RANGE_ORIGIN;
    await page.route("**/*", (route) =>
      new URL(route.request().url()).origin === origin ? route.continue() : route.abort(),
    );
    await page.addInitScript(() => {
      document.addEventListener("securitypolicyviolation", (event) => {
        document.documentElement.dataset.cspViolation = event.violatedDirective;
      });
    });
    const response = await page.goto(origin);
    const csp = response?.headers()["content-security-policy"] ?? "";
    assert.match(csp, /script-src 'nonce-[A-Za-z0-9+/_=-]+' 'strict-dynamic'/);
    assert.doesNotMatch(csp, /unsafe-(?:inline|eval)/);
    await page.fill("#email", credentials.email);
    await page.fill("#password", credentials.password);
    await page.fill("#totp", totp(secret));
    await page.click("#login button[type=submit]");
    await page.waitForSelector("#view-scoreboard");
    assert.equal(await page.locator("html").getAttribute("data-csp-violation"), null);
    await page.reload();
    await page.waitForSelector("#view-scoreboard");
    assert.ok(
      !(await page.evaluate(() => /__Host-range_(session|refresh)=/.test(document.cookie))),
      "Operator credentials must be invisible to page scripts",
    );
    await page.click('a[href="#catalog"]:visible');
    await page.waitForSelector("#catalog-connect");
    await page.click("#catalog-import");
    await page.fill("#catalog-import-json", "{}");
    await page.click("#catalog-import-submit");
    await page.waitForSelector("#catalog-import-message:not(:empty)");
    await page.click("#catalog-import-cancel");
    assert.equal(await page.inputValue("#catalog-import-json"), "");
    await page.click("#sign-out");
    await page.getByText("Signed out.", { exact: true }).waitFor();
    assert.equal(await page.locator("html").getAttribute("data-csp-violation"), null);
    await page.reload();
    await page.waitForSelector("#login");
  } finally {
    await browser.close();
  }
}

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
    assert(!migrate(owner));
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
