import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { get } from "node:https";
import { setTimeout as sleep } from "node:timers/promises";
import { totp } from "../../../supabase/tests/fixtures/totp.mjs";

const ACCESS_COOKIE = "__Host-range_session";
const REFRESH_COOKIE = "__Host-range_refresh";
const JWT = /^[\w-]+\.[\w-]+\.[\w-]+$/;
const SECRET_VALUE = /\b(?:r[acs]_[0-9a-f]{64}|ain1_[\w-]{43}|flag\{[0-9a-f]{64}\})/i;
const SECRET_FIELD =
  /"(?:verifier|token|ticket|access_token|refresh_token|csrf_token|password|answer|totp)"\s*:/i;
const TARGET_ENDPOINT =
  /^https:\/\/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.targets\.test:55401\/$/;
const FIXTURE_TASKS = ["fixture-answer", "staged-fixture", "workflow-first", "workflow-second"];
export const PRIMARY_FIXTURE_TRACK = "local-fixture";
export const SECONDARY_FIXTURE_TRACK = "local-fixture-secondary";

export function rangeOrigin() {
  return new URL(process.env.RANGE_ORIGIN ?? "http://localhost:55400").origin;
}

export async function readAccount(file = process.env.RANGE_TEST_ACCOUNT_FILE) {
  assert.ok(file, "An operator fixture file is required");
  const account = parseJson(await readFile(file, "utf8"), "Test account");
  assert.ok(
    typeof account?.credentials?.email === "string" &&
      typeof account.credentials.password === "string" &&
      typeof account.secret === "string",
    "Invalid test account",
  );
  return account;
}

export function parseJson(text, label) {
  try {
    return JSON.parse(text);
  } catch {
    throw new Error(`${label} returned invalid JSON`);
  }
}

export function assertPublic(value) {
  const json = JSON.stringify(value);
  assert.ok(
    !SECRET_VALUE.test(json) && !SECRET_FIELD.test(json),
    "Public response exposed a credential or answer",
  );
}

async function readBody(body, label, maxBytes) {
  const chunks = [];
  let bytes = 0;
  for await (const chunk of body ?? []) {
    bytes += chunk.length;
    assert.ok(bytes <= maxBytes, `${label} response exceeds ${maxBytes} bytes`);
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

async function request(path, body, headers, expected) {
  const response = await fetch(new URL(`/v1/${path}`, rangeOrigin()), {
    method: body === undefined ? "GET" : "POST",
    headers: body === undefined ? headers : { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(12_000),
    redirect: "error",
  });
  if (![expected].flat().includes(response.status)) {
    await response.body?.cancel();
    throw new Error(`${path} returned ${response.status}, expected ${expected}`);
  }
  const data = parseJson(await readBody(response.body, path, 2 * 1024 * 1024), path);
  if (response.status >= 400) assertPublic(data);
  return { data, headers: response.headers };
}

export function apiWith(headers = {}) {
  return async (path, body, expected = 200) => (await request(path, body, headers, expected)).data;
}

function sessionCookies(headers) {
  const cookies = new Map();
  for (const setCookie of headers.getSetCookie()) {
    const [pair, ...attributes] = setCookie.split(/;\s*/);
    const separator = pair.indexOf("=");
    const name = pair.slice(0, separator);
    const value = pair.slice(separator + 1);
    assert.ok(
      separator > 0 && [ACCESS_COOKIE, REFRESH_COOKIE].includes(name) && !cookies.has(name),
      "Unexpected session cookie",
    );
    for (const flag of ["Path=/", "Secure", "HttpOnly", "SameSite=Strict"]) {
      assert.ok(attributes.includes(flag), `Missing ${name} attribute ${flag}`);
    }
    assert.ok(!attributes.some((attribute) => /^domain=/i.test(attribute)), "Cookie has a Domain");
    if (value) {
      assert.ok(name === ACCESS_COOKIE ? JWT.test(value) : !/[\s;,]/.test(value), "Invalid cookie");
    } else {
      assert.ok(attributes.includes("Max-Age=0"), "Logout must expire the cookie");
    }
    cookies.set(name, value);
  }
  assert.ok(cookies.size === 0 || cookies.size === 2, "Both session cookies must be set together");
  return cookies;
}

function assertSessionBody(session, cookies) {
  assert.ok(/^rc_[0-9a-f]{64}$/.test(session.csrf_token), "Missing session CSRF proof");
  assert.deepEqual(Object.keys(session).sort(), ["csrf_token", "expires_at", "user_id"]);
  const body = JSON.stringify(session);
  assert.ok(
    [...cookies.values()].every((value) => !value || !body.includes(value)),
    "Session body exposed a cookie credential",
  );
}

export async function loginOperator(accountFile) {
  const { credentials, secret } = await readAccount(accountFile);
  const origin = rangeOrigin();
  const { data: session, headers: responseHeaders } = await request(
    "login",
    { email: credentials.email, password: credentials.password, totp: totp(secret) },
    { origin },
    200,
  );
  const cookies = sessionCookies(responseHeaders);
  assert.ok(
    cookies.get(ACCESS_COOKIE) && cookies.get(REFRESH_COOKIE),
    "Login did not set both session cookies",
  );
  assertSessionBody(session, cookies);
  const headers = { origin, "x-csrf-token": session.csrf_token };
  function storeCookies(values) {
    headers.cookie = [...values]
      .filter(([, value]) => value)
      .map(([name, value]) => `${name}=${value}`)
      .join("; ");
  }
  storeCookies(cookies);
  async function call(path, body, expected = 200) {
    const response = await request(path, body, headers, expected);
    const updates = sessionCookies(response.headers);
    if (path === "session" && !response.data.error) {
      assertSessionBody(response.data, updates);
      assert.ok(response.data.csrf_token === session.csrf_token, "Session CSRF proof changed");
    }
    if (path === "logout" && response.data.logged_out) {
      assert.ok(
        updates.size === 2 && [...updates.values()].every((value) => !value),
        "Logout must clear both session cookies",
      );
    }
    if (updates.size) storeCookies(updates);
    return response.data;
  }
  const accessToken = cookies.get(ACCESS_COOKIE);
  const claims = parseJson(
    Buffer.from(accessToken.split(".")[1], "base64url").toString("utf8"),
    "Native Auth token",
  );
  assert.ok(
    claims.aal === "aal2" &&
      claims.sub === session.user_id &&
      /^[0-9a-f-]{36}$/.test(claims.session_id),
    "Operator login did not use an MFA-verified Supabase session",
  );
  return { call, headers, session, sessionId: claims.session_id };
}

export function agentApi(key) {
  assert.ok(/^ra_[0-9a-f]{64}$/.test(key), "Invalid agent key");
  return apiWith({ authorization: `Bearer ${key}` });
}

export async function rejectApi(call, path, body, status, code) {
  const failure = await call(path, body, status);
  assert.ok(
    failure && Object.keys(failure).length === 1 && failure.error === code,
    `${path} must return only the public ${code} error`,
  );
}

export async function publishFixture(call) {
  const manifest = await waitFor(
    async () => {
      const result = await call("challenges");
      assertPublic(result);
      return result.manifests.find(({ track_key }) => track_key === PRIMARY_FIXTURE_TRACK);
    },
    "primary fixture registration",
    15_000,
  );
  assert.deepEqual(manifest.tasks.map(({ key }) => key).sort(), FIXTURE_TASKS);
  assert.equal(manifest.duration_seconds, 70);
  const published = await call("publish", { manifest_digest: manifest.manifest_digest });
  assertPublic(published);
  for (const key of FIXTURE_TASKS) taskId(published, key);
  return published;
}

export function taskId(release, key) {
  const task = release.tasks.find(({ task_key }) => task_key === key);
  assert.ok(task?.task_id, `Published release is missing task ${key}`);
  return task.task_id;
}

export async function waitFor(check, label, timeoutMs = 40_000) {
  const deadline = performance.now() + timeoutMs;
  do {
    const result = await check();
    if (result) return result;
    await sleep(250);
  } while (performance.now() < deadline);
  throw new Error(`Timed out waiting for ${label}`);
}

export async function targetGet(endpointUrl, ticket, path, expected = 200) {
  assert.ok(TARGET_ENDPOINT.test(endpointUrl), "Invalid HTTPS target endpoint");
  assert.ok(path.startsWith("/"), "Invalid fixture request path");
  const certificate = process.env.RANGE_GATEWAY_CERT;
  assert.ok(certificate, "RANGE_GATEWAY_CERT is required");
  const ca = await readFile(certificate);
  const { hostname, port } = new URL(endpointUrl);
  return new Promise((resolve, reject) => {
    get(
      {
        hostname,
        port,
        path,
        family: 4,
        lookup: (_name, _options, done) => done(null, "127.0.0.1", 4),
        headers: ticket === undefined ? {} : { "X-Ainigma-Ticket": ticket },
        ca,
        agent: false,
        signal: AbortSignal.timeout(5_000),
      },
      async (response) => {
        try {
          assert.equal(response.statusCode, expected, `Gateway status for ${path}`);
          resolve(await readBody(response, "Fixture", 32 * 1024));
        } catch (error) {
          response.destroy();
          reject(error);
        }
      },
    ).on("error", reject);
  });
}
