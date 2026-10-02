import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import { Session } from "node:inspector/promises";
import { setTimeout as delay } from "node:timers/promises";
import { createServerClient } from "@supabase/ssr";
import { COURSE_DEFINITIONS } from "../src/lib/learning/generated/course-manifest.ts";

/** @typedef {import("@ainigma/supabase-types/public").Database} Database */

const rpcPrefix = "/rest/v1/rpc/";
const round = (value) => Math.round(value * 100) / 100;
function percentile(values, fraction) {
  const sorted = values.toSorted((a, b) => a - b);
  return round(sorted[Math.max(0, Math.ceil(sorted.length * fraction) - 1)]);
}

function concurrency(fetches) {
  const events = fetches.flatMap(({ startMs, endMs }) => [
    [startMs, 1],
    [endMs, -1],
  ]);
  let active = 0;
  let maximum = 0;
  for (const [, change] of events.sort((a, b) => a[0] - b[0] || a[1] - b[1])) {
    active += change;
    maximum = Math.max(maximum, active);
  }
  return maximum;
}

function summarize(samples) {
  assert(samples.length > 0, "A benchmark group must contain successful samples.");
  const calls = Object.fromEntries(
    Object.entries(
      Object.groupBy(
        samples.flatMap((sample) => sample.fetches),
        (span) => span.path,
      ),
    ).map(([path, spans]) => [path, spans.length / samples.length]),
  );
  return {
    samples: samples.length,
    medianMs: percentile(
      samples.map((sample) => sample.durationMs),
      0.5,
    ),
    p95Ms: percentile(
      samples.map((sample) => sample.durationMs),
      0.95,
    ),
    medianFirstByteMs: percentile(
      samples.map((sample) => sample.firstByteMs),
      0.5,
    ),
    medianWireBytes: percentile(
      samples.map((sample) => sample.wireBytes),
      0.5,
    ),
    maxConcurrentRpcs: Math.max(
      ...samples.map((sample) =>
        concurrency(sample.fetches.filter((span) => span.path.startsWith(rpcPrefix))),
      ),
    ),
    callsPerRequest: calls,
    claimsChecksPerRequest:
      samples.reduce((sum, sample) => sum + sample.claimsChecks, 0) / samples.length,
    rpcMedianMs: Object.fromEntries(
      Object.entries(
        Object.groupBy(
          samples.flatMap((sample) => sample.fetches),
          (span) => span.path,
        ),
      ).map(([path, spans]) => [
        path,
        percentile(
          spans.map((span) => span.endMs - span.startMs),
          0.5,
        ),
      ]),
    ),
  };
}

export async function benchmarkAuthRequests({
  request,
  forceRefresh,
  callback,
  api,
  publishableKey,
  cookieJar,
  fetch,
  requestTimings,
}) {
  const sampleCount = Number(process.env.AINIGMA_AUTH_BENCHMARK_SAMPLES ?? 20);
  assert(Number.isInteger(sampleCount) && sampleCount >= 5 && sampleCount <= 50);
  /** @type {import("@supabase/supabase-js").SupabaseClient<Database>} */
  const client = createServerClient(api, publishableKey, {
    global: { fetch },
    cookies: {
      getAll: () => [...cookieJar].map(([name, value]) => ({ name, value })),
      setAll: (cookies) => cookies.forEach(({ name, value }) => cookieJar.set(name, value)),
    },
  });
  // Observe the SSR SDK's actual method entry. Its CommonJS Auth class differs
  // from the ESM admin client's class; keep async counts independent of V8 coverage.
  const authPrototype = Object.getPrototypeOf(client.auth);
  const claimsDescriptor = Object.getOwnPropertyDescriptor(authPrototype, "getClaims");
  const getClaims = authPrototype.getClaims;
  assert.equal(typeof getClaims, "function");
  authPrototype.getClaims = function (...args) {
    const timing = requestTimings.getStore();
    if (timing) timing.claimsChecks++;
    return getClaims.apply(this, args);
  };
  try {
    // Discovery is outside timing samples. Report and bound recovery from the
    // exact known local PostgREST 16.2 error; all other failures are terminal.
    let discoveryClockFailures = 0;
    async function discover(name) {
      for (let attempt = 0; attempt < 3; attempt++) {
        const result = await client.rpc(name);
        if (!result.error) return result.data;
        const clockFailure =
          result.error.code === "PGRST303" && result.error.message === "JWT issued at future";
        if (!clockFailure || attempt === 2) {
          const code = /^[A-Z0-9]{1,16}$/.test(result.error.code) ? result.error.code : "unknown";
          throw new Error(`Benchmark fixture ${name} failed (${code}).`);
        }
        discoveryClockFailures++;
        await delay(1100);
      }
      throw new Error("Unreachable discovery retry state.");
    }
    const [catalog, workspace] = await Promise.all([
      discover("list_available_courses"),
      discover("get_my_learning_workspace"),
    ]);
    const course = catalog.find(
      (offering) =>
        COURSE_DEFINITIONS.some(
          (definition) => definition.courseDefinitionKey === offering.course_definition_key,
        ) &&
        workspace.courses.some(
          (member) =>
            member.offering_key === offering.offering_key &&
            member.course_definition_key === offering.course_definition_key,
        ),
    );
    assert(course, "The seeded multi-course learner must have an authored, published course.");
    const courseKey = `${course.course_definition_key}-${course.offering_key}`;
    const assignment = workspace.assignments.find(
      (item) =>
        item.offering_key === course.offering_key &&
        item.course_definition_key === course.course_definition_key,
    );
    assert(
      assignment,
      "The course must have a published assignment for the read-only endpoint benchmark.",
    );
    const cursor = workspace.activity[0]?.event_id ?? 1;
    const anonymous = { headers: { cookie: "" } };
    const cases = [
      { name: "anonymous_login", path: "/login/", status: 200, options: anonymous },
      { name: "anonymous_home", path: "/", status: 200, options: anonymous },
      { name: "anonymous_private_api", path: "/api/activity", status: 401, options: anonymous },
      { name: "status_404", path: "/status/404/", status: 404 },
      { name: "public_asset_missing", path: "/course-assets/not-found", status: 404 },
      { name: "authenticated_login", path: "/login/", status: 302 },
      { name: "authenticated_home", path: "/", status: 200 },
      { name: "desk", path: "/desk/", status: 200 },
      { name: "activity", path: "/activity/", status: 200 },
      {
        name: "activity_cursor",
        path: `/activity/?before=${cursor}`,
        status: workspace.activity.length > 1 ? 200 : 302,
      },
      { name: "announcements", path: "/announcements/", status: 200 },
      { name: "course_overview", path: `/courses/${courseKey}/`, status: 200 },
      { name: "course_missing", path: "/courses/test-course-a-missing/", status: 404 },
      { name: "activity_api", path: "/api/activity", status: 200 },
      {
        name: "realtime_session",
        path: "/api/activity/realtime-session",
        status: 200,
        options: {
          method: "POST",
          headers: { origin: "http://localhost:4323", "content-type": "application/json" },
          body: "{}",
        },
      },
      {
        name: "assignment_workspace",
        path: `/api/courses/${courseKey}/assignment-workspace?assignmentKey=${encodeURIComponent(assignment.assignment_key)}`,
        status: 200,
      },
      {
        name: "course_member_denied",
        path: `/api/courses/test-course-a-missing/assignment-workspace?assignmentKey=${encodeURIComponent(assignment.assignment_key)}`,
        status: 403,
      },
    ];
    const results = [];
    const failures = [];
    async function measure(scenario, options = {}) {
      const response = await request(scenario.path, { ...scenario.options, ...options });
      const sample = {
        status: response.status,
        durationMs: round(response.durationMs),
        firstByteMs: round(response.firstByteMs),
        wireBytes: response.wireBytes,
        claimsChecks: response.claimsChecks,
        fetches: response.fetches.map((span) => ({
          path: span.path,
          status: span.status,
          startMs: round(span.startMs),
          endMs: round(span.endMs),
        })),
      };
      if (response.clockFailure) {
        failures.push({ route: scenario.name, ...sample });
        return null;
      }
      assert.equal(response.status, scenario.status, `Unexpected status for ${scenario.name}.`);
      const paths = sample.fetches.map((span) => span.path);
      assert.equal(
        new Set(paths).size,
        paths.length,
        `Duplicate outbound call on ${scenario.name}.`,
      );
      const anonymousPage =
        scenario.name === "anonymous_login" || scenario.name === "anonymous_home";
      const publicResource =
        scenario.name === "status_404" || scenario.name === "public_asset_missing";
      assert.equal(
        response.claimsChecks,
        anonymousPage || publicResource ? 0 : 1,
        `Unexpected identity verification count on ${scenario.name}.`,
      );
      return sample;
    }

    for (const scenario of cases) {
      const first = await measure(scenario);
      for (let warmup = 0; warmup < 2; warmup++) {
        if (!(await measure(scenario))) await delay(1100);
      }
      const samples = [];
      for (let i = 0; i < sampleCount; i++) {
        const sample = await measure(scenario);
        if (sample) samples.push(sample);
      }
      assert(samples.length >= Math.ceil(sampleCount * 0.8), "Too many failed benchmark requests.");
      results.push({
        route: scenario.name,
        path: scenario.path,
        mode: "local",
        first,
        ...summarize(samples),
        rawSamples: samples,
      });
    }

    // Controlled additional latency makes independent-vs-serial work visible
    // while still exercising real SDK, Auth, database and rendering code.
    for (const name of [
      "authenticated_home",
      "desk",
      "activity",
      "course_overview",
      "assignment_workspace",
    ]) {
      const scenario = cases.find((item) => item.name === name);
      const samples = [];
      for (let i = 0; i < 5; i++) {
        const sample = await measure(scenario, { rpcDelayMs: 100 });
        if (sample) samples.push(sample);
      }
      results.push({
        route: name,
        path: scenario.path,
        mode: "rpc_plus_100ms",
        ...summarize(samples),
        rawSamples: samples,
      });
    }

    const desk = cases.find((item) => item.name === "desk");
    const concurrentSamples = [];
    const concurrentStart = performance.now();
    for (let batch = 0; batch < 5; batch++) {
      const samples = await Promise.all(Array.from({ length: 4 }, () => measure(desk)));
      concurrentSamples.push(...samples.filter(Boolean));
    }
    results.push({
      route: "desk",
      path: desk.path,
      mode: "concurrency_4",
      ...summarize(concurrentSamples),
      requestsPerSecond: round(
        (concurrentSamples.length * 1000) / (performance.now() - concurrentStart),
      ),
      rawSamples: concurrentSamples,
    });

    // Count route passes, client construction and identity verification separately
    // from latency measurements, so V8 coverage overhead cannot skew timings.
    const inspector = new Session();
    const chainCounts = [];
    inspector.connect();
    try {
      await inspector.post("Profiler.enable");
      await inspector.post("Profiler.startPreciseCoverage", { callCount: true, detailed: true });
      const functionNames = new Set([
        "initializeRequestPipeline",
        "getServerSupabaseClient",
        "createServerClient",
        "rewriteToStatus",
        "rewriteToNotFound",
      ]);
      for (const scenario of cases) {
        await inspector.post("Profiler.takePreciseCoverage");
        const sample = await measure(scenario);
        assert(sample, "Call-chain coverage needs a successful request.");
        const { result } = await inspector.post("Profiler.takePreciseCoverage");
        const counts = {};
        for (const script of result) {
          for (const fn of script.functions) {
            if (functionNames.has(fn.functionName) && fn.ranges[0].count) {
              counts[fn.functionName] = (counts[fn.functionName] ?? 0) + fn.ranges[0].count;
            }
          }
        }
        assert.equal(
          counts.createServerClient ?? 0,
          scenario.name === "status_404" || scenario.name === "public_asset_missing" ? 0 : 1,
          `Unexpected SSR client count on ${scenario.name}.`,
        );
        assert.equal(
          counts.initializeRequestPipeline,
          scenario.name === "course_missing" ? 2 : 1,
          `Repeated route pass on ${scenario.name}.`,
        );
        chainCounts.push({ route: scenario.name, claimsChecks: sample.claimsChecks, counts });
      }
      await inspector.post("Profiler.stopPreciseCoverage");
    } finally {
      inspector.disconnect();
    }

    const refreshSamples = [];
    for (let i = 0; i < 3; i++) {
      forceRefresh();
      const sample = await measure(cases.find((item) => item.name === "activity"));
      if (sample) {
        assert.equal(sample.fetches.filter((span) => span.path === "/auth/v1/token").length, 1);
        refreshSamples.push(sample);
      } else await delay(1100);
    }
    if (refreshSamples.length)
      results.push({
        route: "activity",
        mode: "forced_refresh",
        ...summarize(refreshSamples),
        rawSamples: refreshSamples,
      });

    const report = {
      measuredAt: new Date().toISOString(),
      node: process.version,
      scope:
        "Built Astro in-process handler; real local Supabase; response fully consumed; logging muted; fetch timings end at response headers; setup/discovery and known clock failures excluded from successful-request percentiles.",
      sampleCount,
      discoveryClockFailures,
      callback: { durationMs: round(callback.durationMs), fetches: callback.fetches },
      results,
      chainCounts,
      clockFailures: failures,
    };
    if (process.env.AINIGMA_AUTH_BENCHMARK_OUTPUT) {
      await writeFile(
        process.env.AINIGMA_AUTH_BENCHMARK_OUTPUT,
        `${JSON.stringify(report, null, 2)}\n`,
      );
    }
    process.stdout.write(
      `${JSON.stringify(
        {
          ...report,
          results: results.map(({ rawSamples: _rawSamples, first, ...result }) => ({
            ...result,
            firstMs: first?.durationMs,
          })),
        },
        null,
        2,
      )}\n`,
    );
  } finally {
    if (claimsDescriptor) Object.defineProperty(authPrototype, "getClaims", claimsDescriptor);
    else delete authPrototype.getClaims;
  }
}
