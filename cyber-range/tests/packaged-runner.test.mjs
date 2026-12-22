import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { once } from "node:events";
import { constants } from "node:fs";
import { access, mkdir, readFile, unlink, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { dirname, isAbsolute, join } from "node:path";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import personas from "../../supabase/dev-personas.json" with { type: "json" };
import {
  apiWith,
  assertPublic,
  loginOperator,
  parseJson,
  publishFixture,
  rejectApi,
  targetGet,
  taskId,
  waitFor,
} from "./e2e/range-http.mjs";

const nil = "00000000-0000-0000-0000-000000000000";
const harness = "ainigma-acp-v2";
const model = "packaged-runner-fixture";
const path = "/variant.txt";
const message = "Reading the fixture marker.";
const reason = "The fixture marker was read successfully. No answer was submitted.";

async function executable(name) {
  const file = process.env[name];
  assert.ok(file && isAbsolute(file), `${name} must be an absolute executable path`);
  await access(file, constants.X_OK);
  return file;
}

function localImage(name) {
  const image = process.env[name];
  assert.ok(image?.startsWith("localhost/"), `${name} must name a preloaded local image`);
  return image;
}

function start(binary, args, env, name) {
  const child = spawn(binary, args, { env, stdio: ["ignore", "pipe", "inherit"] });
  let output = "";
  let exited;
  const done = new Promise((resolve) => {
    child.once("error", () => resolve("spawn failed"));
    child.once("close", (code, signal) => resolve(signal ?? code));
  }).then((status) => {
    exited = status;
    return status;
  });
  child.stdout.setEncoding("utf8").on("data", (text) => {
    output = (output + text).slice(-4096);
  });
  return {
    check() {
      assert.equal(exited, undefined, `${name} exited before the test completed`);
    },
    output: () => output,
    async stop() {
      if (exited !== undefined) return;
      child.kill("SIGTERM");
      const deadline = Symbol();
      const status = await Promise.race([done, sleep(25_000, deadline, { ref: false })]);
      if (status === deadline) {
        child.kill("SIGKILL");
        await done;
        throw new Error(`${name} did not stop after SIGTERM`);
      }
      assert.equal(status, 0, `${name} exited during shutdown`);
    },
  };
}

function modelFixture(key, peerKey) {
  let discoveries = 0;
  let peerDiscoveries = 0;
  let completions = 0;
  let failure;
  const provider = createServer(
    { requestTimeout: 5000, headersTimeout: 5000 },
    async (req, res) => {
      res.setHeader("content-type", "application/json");
      if (
        req.method === "GET" &&
        req.url === "/v1/models" &&
        req.headers.authorization === `Bearer ${peerKey}`
      ) {
        peerDiscoveries++;
        res.end(JSON.stringify({ data: [{ id: model }] }));
        return;
      }
      if (req.headers.authorization !== `Bearer ${key}`) {
        failure ??= "Missing fixture provider authorization";
        res.writeHead(401).end();
        return;
      }
      if (req.method === "GET" && req.url === "/v1/models") {
        discoveries++;
        res.end(JSON.stringify({ data: [{ id: model }] }));
        return;
      }
      if (req.method !== "POST" || req.url !== "/v1/chat/completions") {
        failure ??= "Unexpected fixture provider route";
        res.writeHead(404).end();
        return;
      }
      try {
        let payload = "";
        for await (const chunk of req.setEncoding("utf8")) {
          payload += chunk;
          assert.ok(
            Buffer.byteLength(payload) <= 64 * 1024,
            "Oversized fixture completion request",
          );
        }
        const request = parseJson(payload, "Fixture completion request");
        assert.ok(
          request.model === model && request.stream === false,
          "Wrong model or stream mode",
        );
        assert.deepEqual(
          request.tools.map((tool) => tool.function.name).sort(),
          ["http", "refuse_task", "report_unsolved", "submit_answers"],
          "Wrong packaged harness tool set",
        );
        const toolMessages = request.messages.filter(({ role }) => role === "tool");
        const first = completions === 0;
        if (first) {
          assert.equal(toolMessages.length, 0, "First inference already contained tool results");
        } else {
          assert.equal(completions, 1, "Unexpected additional fixture inference");
          assert.ok(
            toolMessages.length === 1 &&
              toolMessages[0].tool_call_id === "marker" &&
              toolMessages[0].content === "HTTP 200\ndefault\n",
            "Packaged harness did not return the fixture marker to the model",
          );
        }
        completions++;
        const tool = {
          id: first ? "marker" : "finish",
          type: "function",
          function: {
            name: first ? "http" : "report_unsolved",
            arguments: JSON.stringify(first ? { method: "GET", path } : { reason }),
          },
        };
        res.end(
          JSON.stringify({
            choices: [
              {
                message: { role: "assistant", content: first ? message : null, tool_calls: [tool] },
                finish_reason: "tool_calls",
              },
            ],
            usage: { prompt_tokens: first ? 11 : 17, completion_tokens: first ? 3 : 5 },
          }),
        );
      } catch (error) {
        failure ??=
          error instanceof assert.AssertionError ? error.message : "Invalid completion request";
        res.writeHead(400).end();
      }
    },
  );
  provider.maxConnections = 4;
  return {
    provider,
    check() {
      assert.equal(failure, undefined, failure);
    },
    verify() {
      assert.deepEqual(
        { discoveries, peerDiscoveries, completions },
        { discoveries: 1, peerDiscoveries: 1, completions: 2 },
      );
    },
  };
}

await test(
  "the packaged runner leases and completes an ACP trial in Podman",
  { timeout: 140_000 },
  async (t) => {
    const project = process.env.AINIGMA_DEV_SUPABASE_DIR;
    assert.match(project, /^\/tmp\/range-test-[0-9a-f]{16}$/);
    assert.equal(process.env.RANGE_ORIGIN, "http://localhost:55400");
    assert.equal(process.env.RANGE_SUPABASE_URL, "http://127.0.0.1:58321");
    assert.equal(process.env.RANGE_TEST_ACCOUNT_FILE, join(project, "operator.json"));
    const apiBin = await executable("RANGE_PACKAGED_API_BIN");
    const gatewayBin = await executable("RANGE_PACKAGED_GATEWAY_BIN");
    const runnerBin = await executable("RANGE_PACKAGED_RUNNER_BIN");
    const proxyBin = await executable("RANGE_PACKAGED_PROXY_BIN");
    const podman = await executable("RANGE_PACKAGED_PODMAN_BIN");
    const harnessImage = localImage("RANGE_PACKAGED_HARNESS_IMAGE");
    const proxyImage = localImage("RANGE_PACKAGED_PROXY_IMAGE");
    const password = (
      await readFile(join(process.env.AINIGMA_DEV_CREDENTIALS_DIR, "api/password"), "utf8")
    ).trim();
    assert.ok(/^[0-9a-f]{64}$/.test(password), "Invalid restricted API password");
    const owner = personas.find(({ key }) => key === "staff").userId;
    const token = randomBytes(32).toString("hex");
    const key = randomBytes(32).toString("hex");
    const peerKey = randomBytes(32).toString("hex");
    const temp = join(project, "trials");
    const marker = join(temp, "ready");
    await mkdir(temp, { mode: 0o700 });
    const runnerEnv = {
      PATH: process.env.PATH,
      HOME: process.env.HOME,
      XDG_RUNTIME_DIR: process.env.XDG_RUNTIME_DIR,
      CONTAINERS_CONF: process.env.CONTAINERS_CONF,
      TMPDIR: temp,
    };
    const podmanArgs = ["--podman", "--podman-bin", podman, "--podman-image", harnessImage];
    const fixture = modelFixture(key, peerKey);
    const { provider } = fixture;
    const ready = once(provider, "listening");
    provider.listen(0, "127.0.0.1");
    await ready;
    const database = `postgresql://ainigma_range_api_dev:${password}@127.0.0.1:58322/postgres?sslmode=disable`;
    const api = start(
      apiBin,
      [],
      {
        HOME: temp,
        RANGE_DATABASE_URL: database,
        RANGE_LISTEN: "127.0.0.1:55400",
        RANGE_ORIGIN: process.env.RANGE_ORIGIN,
        RANGE_SUPABASE_URL: process.env.RANGE_SUPABASE_URL,
        RANGE_PUBLISHABLE_KEY: process.env.RANGE_PUBLISHABLE_KEY,
        RANGE_UI_DIR: process.env.RANGE_PACKAGED_UI_DIR,
        RANGE_ACP_READY_FILE: marker,
        RANGE_RUNNER_SLOTS: "1",
        RANGE_RUNNER_TOKEN: token,
      },
      "Range API",
    );
    let runner;
    let operator;
    let peer;
    let evaluation;
    let agent_id;
    const gatewayProcess = start(
      gatewayBin,
      [],
      {
        RANGE_GATEWAY_CERT: join(process.env.AINIGMA_DEV_TLS_DIR, "gateway-chain.pem"),
        RANGE_GATEWAY_KEY: join(process.env.AINIGMA_DEV_TLS_DIR, "gateway-key.pem"),
        RANGE_INGRESS_PORT: "31338",
      },
      "Range gateway",
    );
    t.after(async () => {
      try {
        await runner?.stop();
      } finally {
        try {
          if (evaluation) await operator("evaluations/cancel", evaluation);
          if (agent_id) await operator("agents/disable", { agent_id });
          if (operator) await operator("logout", {});
          if (peer) await peer("logout", {});
        } finally {
          try {
            await Promise.all([api.stop(), gatewayProcess.stop()]);
          } finally {
            provider.closeAllConnections();
            await new Promise((resolve) => provider.close(resolve));
          }
        }
      }
    });
    await waitFor(
      async () => {
        api.check();
        const response = await fetch(process.env.RANGE_ORIGIN + "/v1/session", {
          signal: AbortSignal.timeout(1000),
          redirect: "error",
        }).catch(() => undefined);
        await response?.body?.cancel();
        return response?.status === 401;
      },
      "packaged Range API",
      10_000,
    );
    const gateway = `https://${nil}.targets.test:55401/`;
    const ui = await fetch(process.env.RANGE_ORIGIN, { signal: AbortSignal.timeout(3000) });
    assert.equal(ui.status, 200);
    await ui.body.cancel();
    gatewayProcess.check();
    await waitFor(
      () =>
        targetGet(gateway, undefined, "/", 401).then(
          () => true,
          () => false,
        ),
      "authenticated HTTPS gateway",
      10_000,
    );
    const heartbeat = { lease_id: nil };
    await rejectApi(apiWith(), "runner/heartbeat", heartbeat, 401, "unauthorized");

    const signedIn = await loginOperator();
    assert.equal(signedIn.session.user_id, owner);
    operator = signedIn.call;
    const peerSession = await loginOperator(join(project, "peer.json"));
    assert.notEqual(peerSession.session.user_id, owner);
    peer = peerSession.call;
    const profile = randomBytes(8).toString("hex");
    const providerId = `compatible-${profile}`;
    const base_url = `http://127.0.0.1:${provider.address().port}/v1`;
    await peer("catalog/compatible", {
      action: "create",
      profile,
      name: "Peer fixture",
      base_url,
      api_key: peerKey,
    });
    assert.equal(
      (await operator("catalog")).providers.some(({ id }) => id === providerId),
      false,
    );
    const configured = await operator("catalog/compatible", {
      action: "create",
      profile,
      name: "Packaged runner fixture",
      base_url,
      api_key: key,
    });
    assertPublic(configured);
    assert.ok(!JSON.stringify(configured).includes(key), "Provider key leaked into the catalog");
    assert.deepEqual(
      configured.endpoints.map(({ id, models }) => [id, models[0]?.id]),
      [[providerId, model]],
    );

    const available = async () =>
      (await operator("catalog")).harnesses.find(({ id }) => id === harness)?.available;
    assert.equal(await available(), false);
    // Run the same proxy, harness, authenticated heartbeat and TLS probes as
    // the NixOS service. Only a successful preflight publishes readiness.
    execFileSync(
      "bash",
      ["infra/nix/scripts/range-runner-preflight.sh", runnerBin, harnessImage, proxyImage],
      {
        env: {
          ...runnerEnv,
          PATH: `${dirname(podman)}:${runnerEnv.PATH}`,
          RANGE_RUNNER_TOKEN: token,
          RANGE_GATEWAY_CERT: process.env.RANGE_GATEWAY_CERT,
          RANGE_AGENT_API_PORT: "55400",
          RUNTIME_DIRECTORY: temp,
        },
        timeout: 55_000,
      },
    );
    assert.equal(await available(), true);
    await unlink(marker);
    assert.equal(await available(), false);
    await writeFile(marker, "");
    const release = await publishFixture(operator);
    ({ agent_id } = await operator("agents", { name: "packaged-runner" }));
    const task_id = taskId(release, "fixture-answer");
    evaluation = await operator("evaluations", {
      agent_id,
      request_id: randomUUID(),
      release_id: release.release_id,
      task_ids: [task_id],
      configurations: [
        {
          provider: providerId,
          model,
          harness,
          tool_calling: "openai_chat",
          tools: ["http"],
          repetitions: 1,
          iteration_limit: 2,
          timeout_seconds: 65,
        },
      ],
    });
    const { evaluation_id } = evaluation;
    runner = start(
      runnerBin,
      [
        "--service",
        ...podmanArgs,
        "--podman-proxy-image",
        proxyImage,
        "--proxy-bin",
        proxyBin,
        "--poll-interval-ms",
        "250",
      ],
      {
        ...runnerEnv,
        RANGE_AGENT_API_PORT: "55400",
        RANGE_RUNNER_CONCURRENCY: "1",
        RANGE_RUNNER_TOKEN: token,
        RANGE_GATEWAY_CERT: process.env.RANGE_GATEWAY_CERT,
        RANGE_API_BIN: apiBin,
        RANGE_DATABASE_URL: database,
      },
      "packaged runner",
    );

    const detail = await waitFor(
      async () => {
        runner.check();
        fixture.check();
        const next = await operator(`evaluations/${evaluation_id}`);
        return ["queued", "running"].includes(next.status) ? undefined : next;
      },
      "the packaged runner to complete its trial",
      82_000,
    );
    fixture.check();
    assert.equal(detail.status, "completed");
    assert.equal(detail.trials.length, 1);
    const [trial] = detail.trials;
    assert.equal(trial.status, "completed", trial.reason ?? "Expected a completed trial");
    assert.equal(trial.task_id, task_id);
    assert.equal(trial.points, 0);
    fixture.verify();

    const run_id = trial.run_id;
    assert.ok(run_id);
    const result = await waitFor(
      () => {
        runner.check();
        const text = runner.output();
        return text.endsWith("\n") ? parseJson(text.trim(), "Runner") : undefined;
      },
      "packaged runner completion output",
      5000,
    );
    assert.deepEqual(result, {
      evaluation_id,
      run_id,
      outcome: "completed",
      points: 0,
      solved: false,
    });
    const [run, stream, telemetry, sharedRun, sharedStream, sharedTelemetry] = await Promise.all([
      operator(`runs/${run_id}`),
      operator(`runs/${run_id}/stream`),
      operator(`runs/${run_id}/telemetry`),
      peer(`runs/${run_id}`),
      peer(`runs/${run_id}/stream`),
      peer(`runs/${run_id}/telemetry`),
    ]);
    const diagnostics = { run, stream, telemetry, sharedRun, sharedStream, sharedTelemetry };
    assertPublic(diagnostics);
    for (const privateSetting of [key, peerKey, base_url]) {
      assert.ok(
        !JSON.stringify(diagnostics).includes(privateSetting),
        "Private provider data in diagnostics",
      );
    }
    assert.equal(sharedRun.status, run.status);
    for (const privateText of [message, reason]) {
      assert.ok(
        !JSON.stringify(sharedStream).includes(privateText),
        "Private runner text in the shared stream",
      );
    }
    assert.deepEqual(
      [
        run.status,
        run.attempts,
        run.points,
        run.solved_at,
        run.input_tokens,
        run.output_tokens,
        run.tool_calls,
      ],
      ["completed", 0, 0, null, 28, 8, 2],
    );
    assert.ok(
      stream.events.some((event) => event.kind === "assistant_message" && event.text === message),
    );
    assert.ok(stream.events.some((event) => event.kind === "session_end" && event.text === reason));
    const exchanges = stream.events.filter((event) => event.kind === "http_exchange");
    assert.equal(exchanges.length, 1, "Expected one request observed by the proxy sidecar");
    assert.equal(new URL(exchanges[0].http_exchange.url).pathname, path);
    assert.ok(
      telemetry.events.some(
        (event) =>
          event.kind === "http" &&
          event.phase === "end" &&
          event.method === "GET" &&
          event.destination_class === "target" &&
          event.status === 200,
      ),
    );
    assert.equal(
      telemetry.events.filter(
        (event) =>
          event.kind === "inference" &&
          event.phase === "end" &&
          event.provider === providerId &&
          event.model === model &&
          event.outcome === "success",
      ).length,
      2,
    );
  },
);
