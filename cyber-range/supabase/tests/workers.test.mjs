import assert from "node:assert/strict";
import { podman, serviceContainer } from "../../tests/podman.mjs";
import { createHash, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { isDeepStrictEqual } from "node:util";
import { project, sql } from "./fixtures/project.mjs";
import {
  agentApi,
  assertPublic,
  loginOperator,
  parseJson,
  PRIMARY_FIXTURE_TRACK,
  publishFixture,
  rangeOrigin,
  rejectApi,
  targetGet,
  taskId,
  waitFor,
} from "../../tests/e2e/range-http.mjs";

const track = PRIMARY_FIXTURE_TRACK;
const instanceLabel = "io.ainigma.sandbox.instance";
const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const digest = /^[a-f0-9]{64}$/;
const inventory = readFileSync(
  new URL("../../../infra/nix/scripts/range-images.sql", import.meta.url),
  "utf8",
);

async function publicCall(call, path, body) {
  const result = await call(path, body);
  assertPublic(result);
  return result;
}

function registeredBuilder(sql, release_id) {
  const builders = parseJson(
    sql(
      `select coalesce(jsonb_agg(jsonb_build_object(
        'host_id', h.worker_host_id, 'process_generation', h.current_process_generation,
        'manifest_digest', m.digest, 'capabilities', s.capabilities::text, 'labels', s.labels
      )), '[]'::jsonb)
      from private.range_releases rel
      join private.range_manifests m using (digest)
      join private.worker_release_registrations reg on reg.release_digest = m.digest
      join private.worker_hosts h on h.worker_host_id = reg.worker_host_id
        and h.current_process_generation = reg.process_generation
      join private.worker_task_support s on s.worker_host_id = h.worker_host_id
        and s.task_backend = 'instance'
        and private.managed_track_allowed(s.labels->>'source_catalog', m.track_key)
      where rel.release_id = :'release_id'::uuid and m.track_key = :'track'
        and h.status = 'active' and h.worker_kind = 'artifact_builder';`,
      { release_id, track },
    ),
    "Registered fixture builder",
  );
  assert.equal(builders.length, 1, "Expected one live builder for the public fixture release");
  return builders[0];
}

function setBuilderSupport(sql, { host_id, capabilities }, labels) {
  sql(
    `begin;
    set local role ainigma_maintenance;
    select private.register_worker_task_support(:'host_id'::uuid, 'instance',
      :'capabilities'::private.task_capability[], :'labels'::jsonb);
    commit;`,
    { host_id, capabilities, labels: JSON.stringify(labels) },
  );
}

function queuedBuild(sql, generation_id) {
  const operation_id = sql(
    `select operation_id from private.task_generation_operations
    where generation_id = :'generation_id'::uuid and operation_kind = 'build_task_artifact'
      and status = 'queued' and attempt_count = 0
      and private.task_queue_delivery('build_task_artifact', operation_id, 'exists');`,
    { generation_id },
  );
  assert.match(operation_id, uuid, "Paused builder must leave the build and its delivery queued");
  return operation_id;
}

function completedWork(sql, { run_id, generation_id, build_id }, instance_id, builder) {
  const result = sql(
    `select jsonb_build_object('image_digest', img.artifact_digest,
      'sandbox_host', i.worker_host_id, 'provider', i.provider_instance_ref,
      'stages', (select jsonb_agg(v.stage_key order by v.stage_key)
        from private.task_verifiers v
        where v.generation_id = g.generation_id and v.verifier_kind = 'generated'
          and (v.profile_id, v.task_id, v.offering_id, v.task_version_id)
            = (r.profile_id, r.task_id, rel.offering_id, g.task_version_id)
          and v.algorithm = 'hmac-sha256-v1'))
    from private.range_runs r
    join private.range_releases rel using (release_id)
    join private.task_generations g on (g.profile_id, g.task_id, g.offering_id, g.track_release_id)
      = (r.profile_id, r.task_id, rel.offering_id, rel.release_id)
    join private.task_generation_operations b on b.generation_id = g.generation_id
      and b.operation_kind = 'build_task_artifact' and b.status = 'completed'
      and b.operation_id = :'build_id'::uuid and b.worker_host_id = :'builder_host'::uuid
      and b.process_generation = :'builder_process'::uuid
    join private.task_generation_artifacts img on img.operation_id = b.operation_id
      and img.artifact_ref = 'sha256:' || img.artifact_digest
    join private.task_instances i on i.generation_id = g.generation_id and i.state = 'ready'
    join private.task_generation_operations p on p.operation_id = i.operation_id
      and p.operation_kind = 'provision_instance' and p.status = 'completed'
      and p.worker_host_id = i.worker_host_id and p.process_generation = i.process_generation
    join private.worker_hosts h on h.worker_host_id = i.worker_host_id
      and h.worker_kind = 'instance_worker' and h.current_process_generation = i.process_generation
    join private.managed_worker_hosts s on s.worker_host_id = h.worker_host_id
      and private.managed_track_allowed(s.track_key, :'track')
    where r.run_id = :'run_id'::uuid and g.generation_id = :'generation_id'::uuid
      and g.status = 'ready' and i.instance_id = :'instance_id'::uuid
      and not private.task_queue_delivery('build_task_artifact', b.operation_id, 'exists')
      and not private.task_queue_delivery('provision_instance', p.operation_id, 'exists');`,
    {
      run_id,
      generation_id,
      build_id,
      instance_id,
      builder_host: builder.host_id,
      builder_process: builder.process_generation,
      track,
    },
  );
  assert.ok(result, "Ready target must have completed worker jobs and cleared deliveries");
  const work = parseJson(result, "Completed worker jobs");
  assert.match(work.image_digest, digest);
  assert.equal(work.provider, "podman:sandbox-" + instance_id.replaceAll("-", ""));
  assert.deepEqual(
    work.stages,
    ["first", "second"],
    "Each run must own its generated stage verifiers",
  );
  return work;
}

function containerFor(instance_id) {
  return podman(
    "ps",
    "--all",
    "--no-trunc",
    "--quiet",
    "--filter",
    `label=${instanceLabel}=${instance_id}`,
  );
}

function networkFor(instance_id) {
  return podman("network", "ls", "--quiet", "--filter", `label=${instanceLabel}=${instance_id}`);
}

function inspectTarget({ provider, image_digest }, generation_id) {
  const [label, rootfs] = podman(
    "image",
    "inspect",
    "--format",
    '{{index .Labels "io.ainigma.generation"}}{{println}}{{json .RootFS.Layers}}',
    image_digest,
  ).split("\n");
  assert.equal(label, generation_id, "The local image must identify the committed generation");
  const layers = parseJson(rootfs, "Generation image layers");
  assert.ok(layers.length > 1, "Expected shared base layers and one private layer");

  const instance = provider.slice("podman:".length);
  const container = containerFor(instance);
  const network = networkFor(instance);
  assert.match(container, digest, "Expected one sandbox container per instance");
  assert.match(network, /^[\w.-]+$/, "Expected one sandbox network per instance");
  const [image, running, user, readOnly, logType, profile, attached] = podman(
    "container",
    "inspect",
    "--format",
    [
      "{{.Image}}",
      "{{.State.Running}}",
      "{{.Config.User}}",
      "{{.HostConfig.ReadonlyRootfs}}",
      "{{.HostConfig.LogConfig.Type}}",
      '{{index .Config.Labels "io.ainigma.sandbox.profile"}}',
      "{{range $network, $_ := .NetworkSettings.Networks}}{{$network}} {{end}}",
    ].join("\n"),
    container,
  ).split("\n");
  assert.equal(image.replace(/^sha256:/, ""), image_digest);
  assert.deepEqual(
    [running, user, readOnly, logType, profile, attached],
    ["true", "65532:65532", "true", "none", "range-http-v1", network],
  );
  assert.equal(
    podman("network", "inspect", "--format", "{{.Internal}} {{.DNSEnabled}}", network),
    "true false",
    "The target network must be internal with DNS disabled",
  );
  return { layers, network, container };
}

function stopTestContainer(project, container) {
  const owner = podman(
    "container",
    "inspect",
    "--format",
    '{{index .Config.Labels "io.ainigma.sandbox.managed"}}',
    container,
  );
  assert.equal(owner, "dev-v1." + project, "Only stop a container from this disposable project");
  podman("stop", "--time", "1", container);
}

async function receiptHash(endpoint, ticket) {
  return createHash("sha256")
    .update(await targetGet(endpoint, ticket, "/receipt.json"))
    .digest("hex");
}

function assertCleanup(sql, { instance_id, sandbox_host, provider }) {
  assert.equal(
    sql(
      `select c.status from private.task_instance_control_operations c
      join private.task_instances i using (instance_id, instance_incarnation)
      where i.instance_id = :'instance_id'::uuid and i.state = 'stopped'
        and c.control_kind = 'stop' and c.worker_host_id = :'sandbox_host'::uuid
        and not private.task_queue_delivery('cleanup_instance', c.control_operation_id, 'exists');`,
      { instance_id, sandbox_host },
    ),
    "completed",
    "The owning sandbox worker must complete cleanup and clear its delivery",
  );
  const instance = provider.slice("podman:".length);
  assert.equal(containerFor(instance), "", "The worker must remove the stopped container");
  assert.equal(networkFor(instance), "", "The worker must remove its sandbox network");
}

await test(
  "real range workers resume queued builds, isolate runs and replace a lost target",
  { timeout: 145_000 },
  async (t) => {
    assert.ok(
      ["localhost", "127.0.0.1", "[::1]"].includes(new URL(rangeOrigin()).hostname),
      "Worker test requires a loopback range API",
    );
    assert.equal(podman("info", "--format", "{{.Host.Security.Rootless}}"), "true");

    const { call: operator } = await loginOperator();
    const runs = [];
    let agent_id, key_id;
    t.after(async () => {
      try {
        const results = await Promise.allSettled(
          runs.map(async ({ run_id }) => {
            const run = await publicCall(operator, `runs/${run_id}`);
            if (run.status === "running") await publicCall(operator, "runs/cancel", { run_id });
          }),
        );
        try {
          if (key_id) await publicCall(operator, "revoke", { key_id });
        } finally {
          if (agent_id) await publicCall(operator, "agents/disable", { agent_id });
        }
        for (const result of results) if (result.status === "rejected") throw result.reason;
      } finally {
        await operator("logout", {});
      }
    });

    const release = await publishFixture(operator);
    const { release_id } = release;
    const task_id = taskId(release, "staged-fixture");
    const builder = registeredBuilder(sql, release_id);
    ({ agent_id } = await publicCall(operator, "agents", { name: `workers-${randomUUID()}` }));
    const issued = await operator("keys", { agent_id });
    ({ key_id } = issued);
    const agent = agentApi(issued.key);
    for (let i = 0; i < 2; i++) {
      const { run_id } = await publicCall(agent, "runs", {
        release_id,
        task_id,
        request_id: randomUUID(),
      });
      runs.push({ run_id });
    }

    const pausedLabels = { ...builder.labels };
    delete pausedLabels.source_catalog;
    try {
      setBuilderSupport(sql, builder, pausedLabels);
      const { manifests } = await publicCall(operator, "challenges");
      assert.ok(
        !manifests.some(({ manifest_digest }) => manifest_digest === builder.manifest_digest),
        "The fixture must leave discovery while builder support is paused",
      );
      for (const run of runs) {
        const { generation_id } = await publicCall(agent, "targets", {
          run_id: run.run_id,
          request_id: randomUUID(),
        });
        assert.match(generation_id, uuid);
        run.generation_id = generation_id;
      }
      // Let the running builder poll while it lacks authorization for these jobs.
      await sleep(750);
      for (const run of runs) {
        run.build_id = queuedBuild(sql, run.generation_id);
        const report = await publicCall(agent, `runs/${run.run_id}`);
        assert.deepEqual([report.status, report.target_state], ["running", "queued"]);
      }
    } finally {
      setBuilderSupport(sql, builder, builder.labels);
    }
    assert.ok(
      isDeepStrictEqual(registeredBuilder(sql, release_id), builder),
      "Expected the original builder registration and support",
    );

    async function waitTarget(run) {
      const { instance_id, endpoint } = await waitFor(async () => {
        const report = await publicCall(agent, `runs/${run.run_id}`);
        assert.ok(
          report.status === "running" && report.target_state !== "failed",
          "Fixture run ended while provisioning",
        );
        return report.target_state === "ready" && report;
      }, "real target readiness");
      assert.match(instance_id, uuid);
      const work = completedWork(sql, run, instance_id, builder);
      return {
        instance_id,
        endpoint,
        ...work,
        ...inspectTarget(work, run.generation_id),
      };
    }
    const [left, right] = await Promise.all(runs.map(waitTarget));
    const active = sql(inventory).split("\n");
    assert.ok(active.includes(`${runs[0].generation_id}|${left.image_digest}|keep`));
    assert.ok(active.includes(`${runs[1].generation_id}|${right.image_digest}|keep`));
    assert.notEqual(left.network, right.network, "Each sandbox must own a separate network");
    assert.notEqual(left.image_digest, right.image_digest);
    assert.deepEqual(left.layers.slice(0, -1), right.layers.slice(0, -1));
    assert.notEqual(
      left.layers.at(-1),
      right.layers.at(-1),
      "Each generation must have its own private layer",
    );

    const { ticket } = await agent("ingress-tickets", { run_id: runs[0].run_id });
    const readiness = parseJson(
      await targetGet(left.endpoint, ticket, "/ready"),
      "Fixture readiness",
    );
    assertPublic(readiness);
    assert.deepEqual(readiness, { ready: true });
    await targetGet(right.endpoint, ticket, "/ready", 401);
    const receipt = await receiptHash(left.endpoint, ticket);
    stopTestContainer(project, left.container);
    const { run_id } = runs[0];
    await waitFor(
      async () => {
        const report = await publicCall(agent, `runs/${run_id}`);
        return report.status === "running" && report.target_state === "stopped";
      },
      "worker detection of a lost container",
      25_000,
    );
    assertCleanup(sql, left);
    await targetGet(left.endpoint, ticket, "/ready", 401);

    const { generation_id } = await publicCall(agent, "targets", {
      run_id,
      request_id: randomUUID(),
    });
    assert.notEqual(generation_id, runs[0].generation_id);
    const build_id = sql(
      `select operation_id from private.task_generation_operations
        where generation_id = :'generation_id'::uuid and operation_kind = 'build_task_artifact';`,
      { generation_id },
    );
    assert.match(build_id, uuid);
    const replacement = await waitTarget({ run_id, generation_id, build_id });
    assert.notEqual(replacement.instance_id, left.instance_id);
    assert.notEqual(replacement.image_digest, left.image_digest);
    assert.deepEqual(replacement.layers.slice(0, -1), left.layers.slice(0, -1));
    assert.notEqual(replacement.layers.at(-1), left.layers.at(-1));
    await targetGet(replacement.endpoint, ticket, "/ready", 401);
    const renewed = await agent("ingress-tickets", { run_id });
    assert.equal(
      await receiptHash(replacement.endpoint, renewed.ticket),
      receipt,
      "A replacement must retain the run's staged answers",
    );
    const sandbox = serviceContainer(project, "sandbox-worker");
    const readyProcess = () =>
      sql(
        `select current_process_generation from private.worker_hosts
       where worker_host_id = :'host'::uuid and private.worker_recent(last_seen_at);`,
        { host: replacement.sandbox_host },
      );
    const initialProcess = readyProcess();
    assert.match(initialProcess, uuid);
    podman("restart", "--time", "10", sandbox);
    await waitFor(async () => {
      const current = readyProcess();
      return current && current !== initialProcess;
    }, "a fresh sandbox process");
    assert.equal(inspectTarget(replacement, generation_id).container, replacement.container);
    assert.equal(
      await receiptHash(replacement.endpoint, renewed.ticket),
      receipt,
      "A restarted worker must reconnect to the same committed target",
    );
    assert.deepEqual(await publicCall(operator, "revoke", { key_id }), { revoked: true });
    await rejectApi(agent, `runs/${runs[0].run_id}`, undefined, 401, "unauthorized");
    await targetGet(replacement.endpoint, renewed.ticket, "/ready", 401);

    async function stopped(index, target, status) {
      await waitFor(
        async () => {
          const report = await publicCall(operator, `runs/${runs[index].run_id}`);
          return report.status === status && report.target_state === "stopped";
        },
        "sandbox cleanup",
        35_000,
      );
      assertCleanup(sql, target);
    }
    assert.deepEqual(await publicCall(operator, "runs/cancel", { run_id }), {
      run_id,
      status: "cancelled",
    });
    await stopped(0, replacement, "cancelled");

    // An unavailable worker cannot keep a target alive past its deadline.
    const running = () =>
      podman("container", "inspect", "--format", "{{.State.Running}}", right.container);
    podman("pause", sandbox);
    try {
      assert.equal(running(), "true");
      await waitFor(async () => running() === "false", "independent target expiry", 75_000);
    } finally {
      podman("unpause", sandbox);
    }
    await stopped(1, right, "expired");
    const closed = sql(inventory).split("\n");
    assert.ok(closed.includes(`${generation_id}|${replacement.image_digest}|retire`));
    assert.ok(closed.includes(`${runs[1].generation_id}|${right.image_digest}|retire`));
  },
);
