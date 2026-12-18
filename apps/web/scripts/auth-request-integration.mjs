import assert from "node:assert/strict";
import { AsyncLocalStorage } from "node:async_hooks";
import { execFileSync } from "node:child_process";
import { once } from "node:events";
import { IncomingMessage, ServerResponse } from "node:http";
import { Duplex } from "node:stream";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createServerClient } from "@supabase/ssr";
import { createClient } from "@supabase/supabase-js";
import { localAuthPersonaRecords } from "../src/dev/dev-local-auth.generated.ts";
import { benchmarkAuthRequests } from "./auth-request-benchmark.mjs";

/** @typedef {import("@ainigma/supabase-types/public").Database} Database */

// Exercise the built Astro handler without opening a port or changing services.
// Requires a fresh web build and the already-running, seeded local Supabase stack.
const projectRoot = fileURLToPath(new URL("../../../", import.meta.url));
const status = JSON.parse(
  execFileSync(`${projectRoot}node_modules/.bin/supabase`, ["status", "-o", "json"], {
    cwd: process.env.AINIGMA_AUTH_TEST_SUPABASE_WORKDIR ?? projectRoot,
    encoding: "utf8",
    timeout: 15_000,
    stdio: ["ignore", "pipe", "pipe"],
  }),
);
const api = new URL(status.API_URL);
assert(api.hostname === "127.0.0.1" && api.protocol === "http:", "Use local Supabase only.");
process.env.ASTRO_NODE_AUTOSTART = "disabled";
process.env.SUPABASE_INTERNAL_URL = api.origin;

const nativeFetch = globalThis.fetch;
const NativeDate = globalThis.Date;
const cookieJar = new Map();
const calls = [];
const requestTimings = new AsyncLocalStorage();
const benchmarking = process.argv.includes("--benchmark");
// Present requests the way the production edge forwards them. The Node adapter lets only a
// Host listed in security.allowedDomains set the request URL, and endpoints compare Origin
// with that URL, so a mutation from any other host is rejected as cross-origin.
const edgeHost = "staging.ainigma.ouspg.org";
const edgeOrigin = `https://${edgeHost}`;
let expireAt;
let sessionExpiresAt;
let clockFailures = 0;
globalThis.fetch = async (input, init) => {
  const url = new URL(input instanceof Request ? input.url : input.toString());
  assert.equal(url.origin, api.origin, "Request integration must never contact remote services.");
  calls.push(url.pathname);
  const timing = requestTimings.getStore();
  const span = { path: url.pathname, startMs: performance.now() - (timing?.startedAt ?? 0) };
  timing?.fetches.push(span);
  if (timing?.rpcDelayMs && url.pathname.startsWith("/rest/v1/rpc/")) {
    await delay(timing.rpcDelayMs, undefined, { signal: init?.signal });
  }
  const response = await nativeFetch(input, init);
  span.endMs = performance.now() - (timing?.startedAt ?? 0);
  span.status = response.status;
  if (response.ok && (url.pathname === "/auth/v1/verify" || url.pathname === "/auth/v1/token")) {
    const issued = await response.clone().json();
    sessionExpiresAt = issued.expires_at;
  }
  if (!response.ok && url.pathname.startsWith("/rest/v1/rpc/")) {
    const failure = await response.clone().json();
    const clockFailure = failure.code === "PGRST303" && failure.message === "JWT issued at future";
    if (clockFailure) clockFailures++;
    if (timing) {
      if (clockFailure) timing.clockFailure = true;
      else timing.otherRpcFailure = true;
    }
    diagnostics.push({
      event: "integration.rpc.failure",
      reason: clockFailure ? "issued_at" : "other",
    });
  }
  if (expireAt && url.pathname === "/auth/v1/token") {
    expireAt = undefined;
    globalThis.Date = NativeDate;
  }
  return response;
};
const boundedFetch = (input, init) =>
  nativeFetch(input, { ...init, signal: AbortSignal.timeout(10_000) });
/** @type {import("@supabase/supabase-js").SupabaseClient<Database>} */
const admin = createClient(api.origin, status.SERVICE_ROLE_KEY, {
  auth: { autoRefreshToken: false, persistSession: false },
  global: { fetch: boundedFetch },
});
const logging = { info: console.info, warn: console.warn, error: console.error };
const diagnostics = [];
// Avoid printing cookies, session credentials or framework diagnostics on failure.
console.info = () => {};
console.warn = console.error = (_label, fields) => {
  if (!fields || typeof fields !== "object") return;
  diagnostics.push(
    Object.fromEntries(
      ["event", "rpc_code", "rpc_message", "error_type"]
        .filter(
          (key) => typeof fields[key] === "string" && /^[a-z][a-z0-9_.]{0,95}$/i.test(fields[key]),
        )
        .map((key) => [key, fields[key]]),
    ),
  );
};

try {
  const dist = process.env.AINIGMA_DEV_DIST ?? join(projectRoot, "apps/web/dist");
  const { handler } = await import(pathToFileURL(join(dist, "server/entry.mjs")).href);
  async function request(path, { method = "GET", headers = {}, body, rpcDelayMs = 0 } = {}) {
    assert(Number.isInteger(rpcDelayMs) && rpcDelayMs >= 0 && rpcDelayMs <= 200);
    const timing = { startedAt: performance.now(), fetches: [], rpcDelayMs, claimsChecks: 0 };
    let firstByteMs;
    let wireBytes = 0;
    let wireHeaders = "";
    let headersComplete = false;
    const socket = new Duplex({
      read() {},
      write(chunk, _encoding, done) {
        firstByteMs ??= performance.now() - timing.startedAt;
        wireBytes += chunk.length;
        if (!headersComplete) {
          wireHeaders += chunk.subarray(0, 128 * 1024 - wireHeaders.length).toString("latin1");
          const end = wireHeaders.indexOf("\r\n\r\n");
          if (end !== -1) {
            wireHeaders = wireHeaders.slice(0, end);
            headersComplete = true;
          }
        }
        done();
      },
    });
    socket.remoteAddress = "127.0.0.1";
    const incoming = new IncomingMessage(socket);
    incoming.url = path;
    incoming.method = method;
    incoming.headers = {
      host: edgeHost,
      "x-forwarded-proto": "https",
      cookie: [...cookieJar]
        .map(([name, value]) => `${name}=${encodeURIComponent(value)}`)
        .join("; "),
      ...headers,
    };
    incoming.push(body ? Buffer.from(body) : null);
    if (body) incoming.push(null);
    incoming.complete = true;
    const outgoing = new ServerResponse(incoming);
    outgoing.assignSocket(socket);
    const finished = once(outgoing, "finish");
    let timer;
    const deadline = new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("Astro request integration timed out.")), 30_000);
    });
    try {
      await Promise.race([
        requestTimings.run(timing, async () => {
          handler(incoming, outgoing);
          await finished;
        }),
        deadline,
      ]);
      assert(headersComplete, "The handler must emit a bounded HTTP response header block.");
      const responseHeaders = {};
      const writtenCookies = [];
      for (const header of wireHeaders.split("\r\n").slice(1)) {
        const colon = header.indexOf(":");
        const name = header.slice(0, colon).toLowerCase();
        const value = header.slice(colon + 1).trim();
        if (name === "set-cookie") writtenCookies.push(value);
        else responseHeaders[name] = value;
      }
      for (const cookie of writtenCookies) {
        const pair = cookie.split(";", 1)[0];
        const equals = pair.indexOf("=");
        cookieJar.set(pair.slice(0, equals), decodeURIComponent(pair.slice(equals + 1)));
      }
      if (writtenCookies.length > 0) {
        assert.equal(responseHeaders.pragma, "no-cache", "Cookie writes must forbid caching.");
        assert.match(responseHeaders["cache-control"], /no-store/);
        assert(writtenCookies.every((cookie) => /HttpOnly/i.test(cookie)));
      }
      return {
        status: outgoing.statusCode,
        headers: responseHeaders,
        cookies: writtenCookies,
        calls: timing.fetches.map((span) => span.path),
        clockFailure: timing.clockFailure && !timing.otherRpcFailure,
        durationMs: performance.now() - timing.startedAt,
        firstByteMs,
        wireBytes,
        fetches: timing.fetches,
        claimsChecks: timing.claimsChecks,
      };
    } finally {
      clearTimeout(timer);
      socket.destroy();
    }
  }

  // PostgREST 16.2 can reject freshly issued JWTs: upstream issue #5196,
  // fixed in 16.3. First verify that this returns a private 503 and preserves
  // the session, then retry the whole GET as a new browser request. There are
  // no application retries, token modifications or skipped assertions.
  async function requestWithClockCheck(path, expectedStatus) {
    const writtenCookies = [];
    for (let attempt = 0; attempt < 3; attempt++) {
      const response = await request(path);
      writtenCookies.push(...response.cookies);
      if (response.status !== 503 || !response.clockFailure || attempt === 2) {
        assert.equal(response.status, expectedStatus, `Unexpected response for ${path}.`);
        return { ...response, cookies: writtenCookies };
      }
      assert.match(response.headers["cache-control"], /no-store/);
      assert.equal(response.headers.pragma, "no-cache");
      assert.equal(
        response.headers.location,
        undefined,
        "A clock error must not redirect to login.",
      );
      assert(
        [...cookieJar.values()].some((value) => value.length > 0),
        "A clock error must preserve the browser session.",
      );
      await delay(1100);
    }
    throw new Error("Unreachable request retry state.");
  }

  const anonymous = await request("/api/activity");
  assert.equal(anonymous.status, 401, "Private endpoint must reject an anonymous request.");
  assert.match(anonymous.headers["cache-control"], /no-store/);
  assert.equal(calls.length, 0, "Anonymous rejection must not perform external data work.");
  const anonymousStaff = await request("/staff/");
  assert.equal(anonymousStaff.status, 302);
  assert.match(anonymousStaff.headers.location, /\/login\/\?next=%2Fstaff%2F/);
  assert.match(anonymousStaff.headers["cache-control"], /no-store/);
  assert.deepEqual(anonymousStaff.calls, []);
  const crossOrigin = await request("/auth/start", {
    method: "POST",
    headers: {
      origin: "https://attacker.example",
      "content-type": "application/x-www-form-urlencoded",
    },
    body: "next=%2Fdesk%2F",
  });
  assert.equal(crossOrigin.status, 403, "Mutation origin must be enforced by the real pipeline.");

  // The production callback accepts only the OAuth code flow, which needs GitHub.
  // Store the seeded session exactly as @supabase/ssr does; every later request
  // then refreshes, rewrites and revokes it through the real Astro pipeline.
  async function signInPersona(persona) {
    cookieJar.clear();
    const link = await admin.auth.admin.generateLink({ type: "magiclink", email: persona.email });
    assert(
      link.error === null && link.data.user.id === persona.userId,
      "Authenticate the expected seeded user.",
    );
    const seededSession = createServerClient(api.origin, status.PUBLISHABLE_KEY, {
      global: { fetch: boundedFetch },
      cookies: {
        getAll: () => [...cookieJar].map(([name, value]) => ({ name, value })),
        setAll: (cookies) => cookies.forEach(({ name, value }) => cookieJar.set(name, value)),
      },
    });
    const verified = await seededSession.auth.verifyOtp({
      token_hash: link.data.properties.hashed_token,
      type: "magiclink",
    });
    assert(verified.error === null && verified.data.session, "Sign in the seeded user.");
    assert(cookieJar.size > 0, "The seeded session must be stored as cookies.");
    sessionExpiresAt = verified.data.session.expires_at;
  }
  await signInPersona(
    localAuthPersonaRecords[benchmarking ? "multiCourseParticipant" : "memberCourseA"],
  );

  function forceRefresh() {
    assert(Number.isSafeInteger(sessionExpiresAt), "Auth must return the real session expiry.");
    const staleTime = (sessionExpiresAt + 1) * 1000;
    expireAt = staleTime;
    globalThis.Date = class extends NativeDate {
      constructor(...args) {
        super(...(args.length ? args : [staleTime]));
      }
      static now() {
        return staleTime;
      }
    };
    calls.length = 0;
  }

  if (benchmarking) {
    await benchmarkAuthRequests({
      request,
      forceRefresh,
      api: api.origin,
      origin: edgeOrigin,
      publishableKey: status.PUBLISHABLE_KEY,
      cookieJar,
      fetch: boundedFetch,
      requestTimings,
    });
  } else {
    forceRefresh();
    const activity = await requestWithClockCheck("/activity/", 200);
    assert.equal(
      calls.filter((path) => path === "/auth/v1/token").length,
      1,
      "Activity must refresh only once.",
    );
    assert.equal(
      activity.calls.filter((path) => path === "/rest/v1/rpc/get_my_learning_workspace").length,
      1,
    );
    assert.equal(
      calls.filter((path) => path === "/rest/v1/rpc/list_my_activity").length,
      0,
      "Initial activity must reuse the workspace.",
    );
    assert.match(activity.headers["cache-control"], /no-store/);
    assert(activity.cookies.length > 0, "Astro must forward refreshed cookies.");

    forceRefresh();
    const rewritten = await requestWithClockCheck("/courses/test-course-a-missing/", 404);
    assert.equal(
      calls.filter((path) => path === "/auth/v1/token").length,
      1,
      "A rewrite must keep the refreshed session.",
    );
    assert.match(rewritten.headers["cache-control"], /no-store/);
    assert(rewritten.cookies.length > 0, "Rewrite responses must retain refreshed cookies.");

    calls.length = 0;
    const privateFeed = await requestWithClockCheck("/api/activity", 200);
    assert.equal(
      privateFeed.calls.filter((path) => path === "/rest/v1/rpc/list_my_activity").length,
      1,
    );
    const learnerStaff = await requestWithClockCheck("/staff/", 404);
    assert.match(learnerStaff.headers["cache-control"], /no-store/);
    assert(!learnerStaff.calls.includes("/rest/v1/rpc/list_offering_roster"));
    calls.length = 0;
    const signOut = await request("/auth/sign-out", {
      method: "POST",
      headers: { origin: edgeOrigin, "content-type": "application/json" },
      body: "{}",
    });
    assert.equal(signOut.status, 200, "Sign-out must revoke the new test session.");
    assert.equal(
      calls.filter((path) => path === "/auth/v1/user").length,
      0,
      "Sign-out requires no preliminary identity lookup.",
    );
    assert.equal((await request("/api/activity")).status, 401);

    await signInPersona(localAuthPersonaRecords.staff);
    const staffRoster = await requestWithClockCheck("/staff/", 200);
    assert.match(staffRoster.headers["cache-control"], /no-store/);
    assert.equal(staffRoster.headers["referrer-policy"], "no-referrer");
    assert(staffRoster.calls.includes("/rest/v1/rpc/list_offering_roster"));
    const staffAttempts = await requestWithClockCheck("/staff/?view=attempts", 200);
    assert(staffAttempts.calls.includes("/rest/v1/rpc/list_offering_task_submissions"));
    const staffGrades = await requestWithClockCheck("/staff/?view=grades", 200);
    assert(staffGrades.calls.includes("/rest/v1/rpc/list_offering_task_scores"));
    const absentAttempt = await requestWithClockCheck(
      "/staff/?view=attempts&attempt=2fdd7186-3a4b-4a80-82bf-0ef07b67d332",
      404,
    );
    assert(absentAttempt.calls.includes("/rest/v1/rpc/get_offering_task_submission"));
    assert(!absentAttempt.calls.includes("/rest/v1/rpc/list_offering_task_submissions"));
    const fixtureAttemptId = process.env.AINIGMA_AUTH_TEST_STAFF_ATTEMPT_ID;
    if (fixtureAttemptId) {
      assert.match(fixtureAttemptId, /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/);
      const retainedAttempt = await requestWithClockCheck(
        `/staff/?view=attempts&attempt=${fixtureAttemptId}`,
        200,
      );
      assert.match(retainedAttempt.headers["cache-control"], /no-store/);
      assert(retainedAttempt.calls.includes("/rest/v1/rpc/get_offering_task_submission"));
      assert(!retainedAttempt.calls.includes("/rest/v1/rpc/list_offering_task_submissions"));
    }
    const otherCourse = await requestWithClockCheck(
      "/staff/?offering=test-course-b-test-course-b-local",
      404,
    );
    assert.match(otherCourse.headers["cache-control"], /no-store/);
    assert(!otherCourse.calls.includes("/rest/v1/rpc/list_offering_roster"));
  }
} catch (error) {
  process.stderr.write(
    `${JSON.stringify({ diagnostics: diagnostics.slice(-20), calls: calls.slice(-30) })}\n`,
  );
  throw error;
} finally {
  globalThis.Date = NativeDate;
  globalThis.fetch = nativeFetch;
  Object.assign(console, logging);
  /** @type {import("@supabase/supabase-js").SupabaseClient<Database>} */
  const session = createServerClient(api.origin, status.PUBLISHABLE_KEY, {
    global: { fetch: boundedFetch },
    cookies: {
      getAll: () => [...cookieJar].map(([name, value]) => ({ name, value })),
      setAll: (cookies) => cookies.forEach(({ name, value }) => cookieJar.set(name, value)),
    },
  });
  const { error } = await session.auth.signOut({ scope: "local" });
  if (error) {
    process.exitCode = 1;
    console.error("Request integration session cleanup failed.");
  }
}
if (!process.exitCode && !benchmarking)
  console.log(
    `PASS: Astro refresh, activity reuse, rewrite cookies, staff course authorization and sign-out; ${clockFailures} PostgREST clock failure(s) observed`,
  );
