import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { createServer } from "node:http";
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
const primary = await readAccount();
const owner = sql(
  "select o.user_id from private.range_operators o join auth.users u on u.id = o.user_id where o.enabled and u.email = :'email';",
  { email: primary.credentials.email },
);
const peerFile = join(process.env.AINIGMA_DEV_SUPABASE_DIR, "peer.json");
const binary = join(process.env.CARGO_TARGET_DIR, "debug", "ainigma-range-api");
Object.assign(process.env, {
  HOME: home,
  RANGE_API_BIN: binary,
  RANGE_DATABASE_URL: `postgresql://ainigma_range_api_dev:${password}@127.0.0.1:58322/postgres`,
});
delete process.env.RANGE_CHATGPT_MIGRATE_OWNER;

function migrate(operator, confirmed = true) {
  const result = spawnSync(binary, ["migrate-chatgpt"], {
    env: {
      HOME: home,
      RANGE_DATABASE_URL: process.env.RANGE_DATABASE_URL,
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
});

function plan(authorization) {
  return spawnSync(binary, ["plan"], {
    input: JSON.stringify({
      authorization,
      request: { action: "prepare_codex", model: "fixture" },
    }),
    encoding: "utf8",
    timeout: 10000,
  });
}

async function withApi(run) {
  const server = spawn(binary, [], {
    stdio: "ignore",
    env: Object.fromEntries(
      [
        "RANGE_UI_DIR",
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
    await run();
  } finally {
    server.kill("SIGTERM");
    await exit;
  }
}

await test("one Rust API enforces operator login and CSRF, validates imports and issues single-use browser continuations", (t) =>
  withApi(async () => {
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
    const peer = await loginOperator(peerFile);
    const peerConnection = await peer.call(route, { action: "connect" });
    assert.notEqual(peerConnection.continue_url, continue_url);
    assert.notEqual(peer.session.user_id, session.user_id);
    assert.equal(
      sql(
        `
      select count(distinct (v.decrypted_secret::jsonb)->>'hostId')
      from private.range_provider_secrets p
      join vault.decrypted_secrets v on v.id = p.vault_secret_id
      where p.provider = 'chatgpt' and p.user_id in (:'first', :'peer');
      `,
        { first: session.user_id, peer: peer.session.user_id },
      ),
      "2",
    );
    const peerCatalog = await peer.call("catalog");
    assert.equal(peerCatalog.providers[0].status, "sign_in_required");
    await peer.call(route, { action: "disconnect" });
    await peer.call("logout", {});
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
    const access_token = headers.cookie
      .split("; ")
      .find((cookie) => cookie.startsWith("__Host-range_session="))
      .slice("__Host-range_session=".length);
    const result = plan({ kind: "operator", access_token });
    assert(result.status === 0 && result.stdout === '{"error":"sign_in_required"}');
    assert.notEqual(plan({ kind: "operator", access_token: sessionId }).status, 0);
    assert.notEqual(plan({ kind: "operator", access_token, owner_id: owner }).status, 0);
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
            env: { RANGE_DATABASE_URL: process.env.RANGE_DATABASE_URL },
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
  }));

await test("the operator can edit, use, rotate and remove a compatible endpoint", () =>
  withApi(async () => {
    const { call, headers } = await loginOperator();
    try {
      await compatibleEndpoints(call, headers);
    } finally {
      await call("logout", {});
    }
  }));

async function compatibleEndpoints(call, headers) {
  const first = randomUUID();
  const replacement = randomUUID();
  const initialHeaders = {
    "x-provider-access": randomUUID(),
    "x-provider-tenant": randomUUID(),
    "x-provider-version": randomUUID(),
  };
  const editedHeaders = {
    "x-provider-access": randomUUID(),
    "x-provider-route": randomUUID(),
    "x-provider-version": initialHeaders["x-provider-version"],
  };
  const secretValues = [
    first,
    replacement,
    ...Object.values(initialHeaders),
    ...Object.values(editedHeaders),
  ];
  const headerNames = new Set([...Object.keys(initialHeaders), ...Object.keys(editedHeaders)]);
  const reply = "The fixture connection is available.";
  const model = "fixture-model";
  const initialConnection = { org_id: "org-fixture", project_id: "project-fixture" };
  const editedConnection = { org_id: "org-updated" };
  let connection = initialConnection;
  let providerHeaders = initialHeaders;
  let key = first;
  let discoveries = 0;
  const completions = [];
  const provider = createServer(async (request, response) => {
    const discovering = request.method === "GET" && request.url === "/v1/models";
    if (discovering) discoveries++;
    if (
      request.headers.authorization !== (key === undefined ? undefined : `Bearer ${key}`) ||
      request.headers["openai-organization"] !== connection.org_id ||
      request.headers["openai-project"] !== connection.project_id ||
      [...headerNames].some((name) => request.headers[name] !== providerHeaders[name])
    ) {
      response.writeHead(401);
      response.end(
        request.headers.authorization !== `Bearer ${key}`
          ? JSON.stringify({ error: { code: "invalid_api_key", message: "Key rejected" } })
          : undefined,
      );
      return;
    }
    response.setHeader("content-type", "application/json");
    if (discovering) {
      response.end(JSON.stringify({ data: [{ id: model }] }));
    } else if (request.method === "POST" && request.url === "/v1/chat/completions") {
      try {
        const chunks = [];
        let bytes = 0;
        for await (const chunk of request) {
          bytes += chunk.length;
          if (bytes > 64 * 1024) throw new Error("Oversized fixture completion request");
          chunks.push(chunk);
        }
        completions.push(JSON.parse(Buffer.concat(chunks).toString("utf8")));
        response.end(
          JSON.stringify({ choices: [{ message: { role: "assistant", content: reply } }] }),
        );
      } catch {
        response.writeHead(400);
        response.end();
      }
    } else {
      response.writeHead(404);
      response.end();
    }
  });
  const ready = once(provider, "listening");
  provider.listen(0, "127.0.0.1");
  await ready;
  try {
    const route = "catalog/compatible";
    const profile = randomUUID().replaceAll("-", "");
    const providerId = `compatible-${profile}`;
    const base_url = `http://127.0.0.1:${provider.address().port}/v1`;
    function assertRedacted(result) {
      assertPublic(result);
      const body = JSON.stringify(result);
      assert.ok(
        secretValues.every((value) => !body.includes(value)),
        "Provider credential leaked",
      );
    }
    function assertSameSettings(actual, expected) {
      assert.deepEqual(actual.endpoints, expected.endpoints);
      assert.deepEqual(
        actual.profiles.map(({ revision: _revision, ...settings }) => settings),
        expected.profiles.map(({ revision: _revision, ...settings }) => settings),
      );
    }
    async function checkCompletion(options) {
      const previous = completions.length;
      const result = await call("catalog/chat", {
        request_id: randomUUID(),
        provider: providerId,
        model,
        message: "Is the fixture connection available?",
      });
      assertRedacted(result);
      assert.equal(result.text, reply);
      assert.equal(completions.length, previous + 1);
      const { messages, ...request } = completions.at(-1);
      assert.equal(messages.length, 1);
      assert.equal(messages[0].role, "user");
      assert.match(messages[0].content, /Is the fixture connection available\?/);
      assert.deepEqual(request, { model, stream: false, ...options });
    }

    const create = {
      action: "create",
      profile,
      name: "Fixture provider",
      base_url,
      api_key: first,
      connection: initialConnection,
      headers: initialHeaders,
    };
    await apiWith({ cookie: headers.cookie, origin: headers.origin })(route, create, 403);
    assert.equal(discoveries, 0);
    const connected = await call(route, create);
    assertRedacted(connected);
    assert.deepEqual(connected.profiles, [
      {
        id: profile,
        base_url,
        revision: connected.profiles[0].revision,
        connection: initialConnection,
        header_names: Object.keys(initialHeaders),
      },
    ]);
    assert.match(connected.profiles[0].revision, /^[0-9a-f-]{36}$/);
    assert.deepEqual(
      connected.endpoints[0].models.map(({ id }) => id),
      [model],
    );
    assert.deepEqual(await call(route, create), connected);
    assert.equal(discoveries, 1, "an exact create retry uses the saved endpoint");
    await call(route, { ...create, base_url: base_url + "/other" }, 409);
    await call(route, { ...create, headers: editedHeaders }, 409);
    assert.equal(discoveries, 1, "create cannot rebind or edit a saved provider");

    const edit = {
      action: "configure_endpoint",
      profile,
      name: "Edited fixture provider",
      connection: editedConnection,
      headers: {
        "x-provider-access": editedHeaders["x-provider-access"],
        "x-provider-route": editedHeaders["x-provider-route"],
        "x-provider-tenant": null,
      },
    };
    await call(route, { ...edit, headers: { authorization: "fixture" } }, 400);
    await call(route, { ...edit, base_url: base_url + "/other" }, 400);
    assert.equal(discoveries, 1, "invalid edits fail before contacting the provider");
    const rejectedEdit = await call(route, edit, 502);
    assertRedacted(rejectedEdit);
    assert.deepEqual(rejectedEdit, { error: "authentication_rejected", provider_status: 401 });
    const refreshed = await call(route, { action: "refresh", profile });
    assertSameSettings(refreshed, connected);
    await call(route, { ...edit, expected_revision: connected.profiles[0].revision }, 409);
    assert.equal(discoveries, 3, "a stale edit does not contact the provider");
    connection = editedConnection;
    providerHeaders = editedHeaders;
    const edited = await call(route, {
      ...edit,
      expected_revision: refreshed.profiles[0].revision,
    });
    assertRedacted(edited);
    assert.deepEqual(edited.profiles, [
      {
        id: profile,
        base_url,
        revision: edited.profiles[0].revision,
        connection: editedConnection,
        header_names: Object.keys(editedHeaders),
      },
    ]);
    assert.equal(edited.endpoints[0].name, edit.name);
    assert.equal(discoveries, 4, "connection edits validate the proposed settings by discovery");

    const configureModel = {
      action: "configure_model",
      profile,
      model,
      efforts: ["low", "high"],
    };
    const defaults = {
      reasoning_effort: "low",
      max_tokens: 96,
      temperature: 0.75,
      top_p: 0.5,
      frequency_penalty: -0.5,
      presence_penalty: 0.5,
      verbosity: "low",
      service_tier: "default",
      seed: 42,
      stop: ["Fixture stop"],
      logit_bias: { 42: -10 },
      logprobs: true,
      top_logprobs: 2,
      prompt_cache_key: "fixture-chat",
    };
    const configured = await call(route, {
      ...configureModel,
      defaults,
      expected_revision: edited.profiles[0].revision,
    });
    assert.deepEqual(configured.endpoints[0].models[0].efforts, ["low", "high"]);
    assert.deepEqual(configured.endpoints[0].models[0].defaults, defaults);
    await call(route, { ...configureModel, expected_revision: edited.profiles[0].revision }, 409);
    await call(route, { ...configureModel, defaults: { temperature: 2.5 } }, 400);
    assertSameSettings(await call(route, configureModel), configured);
    assert.equal(discoveries, 4, "editing model defaults does not rediscover models");

    const rejectedRotation = await call(
      route,
      { action: "rotate", profile, api_key: replacement },
      502,
    );
    assertRedacted(rejectedRotation);
    assert.deepEqual(rejectedRotation, { error: "invalid_api_key", provider_status: 401 });
    assertSameSettings(await call(route, { action: "refresh", profile }), configured);
    key = replacement;
    assertSameSettings(
      await call(route, { action: "rotate", profile, api_key: replacement }),
      configured,
    );
    const rotated = await call(route, { action: "refresh", profile });
    assertSameSettings(rotated, configured);
    const catalog = await call("catalog");
    assertRedacted(catalog);
    assert.deepEqual(catalog.profiles, rotated.profiles);
    const modelFromCatalog = catalog.providers.find(({ id }) => id === providerId).models[0];
    assert.equal(modelFromCatalog.default_effort, defaults.reasoning_effort);
    assert.deepEqual(modelFromCatalog.defaults, defaults);
    assert.equal(
      sql(
        `
      select count(*) from private.range_provider_secrets p
      join vault.decrypted_secrets v on v.id = p.vault_secret_id
      join private.range_compatible_endpoints e
        on e.user_id = p.user_id and p.provider = ('compatible-' || e.profile)
      where p.provider = :'provider'
        and (v.decrypted_secret::jsonb)->>'base_url' = :'base_url'
        and (v.decrypted_secret::jsonb)->>'api_key' = :'replacement'
        and (v.decrypted_secret::jsonb)->'headers' = :'headers'::jsonb
        and not exists (
          select from jsonb_array_elements_text(:'secret_values'::jsonb) as s(value)
          where strpos(v.secret, s.value) > 0 or strpos(to_jsonb(e)::text, s.value) > 0
        )
    `,
        {
          provider: providerId,
          base_url,
          replacement,
          headers: JSON.stringify(editedHeaders),
          secret_values: JSON.stringify(secretValues),
        },
      ),
      "1",
    );

    await checkCompletion(defaults);
    const completionLimit = { max_completion_tokens: 384 };
    await call(route, { ...configureModel, defaults: completionLimit });
    await checkCompletion(completionLimit);
    const cleared = await call(route, { ...configureModel, defaults: {} });
    assert.deepEqual(cleared.endpoints[0].models[0].defaults, {});
    await checkCompletion({});

    key = undefined;
    await call(route, { action: "rotate", profile });
    await call(route, { action: "refresh", profile });
    assert.deepEqual((await call(route, { action: "remove", profile })).endpoints, []);
    assert.deepEqual((await call(route, { action: "remove", profile })).profiles, []);
    await call(route, { action: "refresh", profile }, 404);
    assert.equal(
      sql(
        `
      select count(*) from private.range_provider_secrets p
      join vault.decrypted_secrets v on v.id = p.vault_secret_id
      where p.provider = :'provider' and v.decrypted_secret = '{"removed":true}'
    `,
        { provider: providerId },
      ),
      "1",
    );
  } finally {
    const closed = once(provider, "close");
    provider.close();
    await closed;
  }
}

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

await test("the provider records point to encrypted values in Vault", () => {
  assert.equal(
    sql(`
    select count(*) from private.range_provider_secrets p
    join vault.decrypted_secrets v on v.id = p.vault_secret_id
    where length(v.decrypted_secret) > 0 and strpos(v.secret, v.decrypted_secret) = 0;
  `),
    "3",
  );
});
