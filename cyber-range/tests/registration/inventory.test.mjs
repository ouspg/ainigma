import assert from "node:assert/strict";
import { podman, serviceContainer } from "../podman.mjs";
import { copyFileSync, renameSync } from "node:fs";
import { test } from "node:test";
import { project, sql } from "../../supabase/tests/fixtures/project.mjs";
import {
  PRIMARY_FIXTURE_TRACK,
  SECONDARY_FIXTURE_TRACK,
  assertPublic,
  loginOperator,
  waitFor,
} from "../e2e/range-http.mjs";

await test(
  "a restarted builder replaces its track inventory without publishing or building",
  { timeout: 75_000 },
  async (t) => {
    const { call } = await loginOperator();
    t.after(() => call("logout", {}));

    async function discover(expected) {
      const entries = Object.entries(expected);
      const manifests = await waitFor(
        async () => {
          const inventory = await call("challenges");
          assertPublic(inventory);
          if (inventory.manifests.length !== entries.length) return;
          const versions = Object.fromEntries(
            inventory.manifests.map(({ track_key, tasks }) => [
              track_key,
              tasks.find(({ key }) => key === "fixture-answer")?.version,
            ]),
          );
          if (entries.every(([track, version]) => versions[track] === version))
            return inventory.manifests;
        },
        "builder inventory " + JSON.stringify(expected),
        15_000,
      );
      const registered = sql(`
        select r.release_digest from private.worker_release_registrations r
        join private.worker_hosts h on h.worker_host_id = r.worker_host_id
          and h.current_process_generation = r.process_generation
        where h.worker_kind = 'artifact_builder' and h.status = 'active'
        order by r.release_digest;`);
      assert.deepEqual(
        registered.split("\n").filter(Boolean),
        manifests.map((row) => row.manifest_digest).sort(),
      );
      return Object.fromEntries(manifests.map((row) => [row.track_key, row.manifest_digest]));
    }

    async function publish(manifest_digest) {
      const published = await call("publish", { manifest_digest });
      assertPublic(published);
      assert.deepEqual(await call("publish", { manifest_digest }), published);
    }

    const original = {
      [PRIMARY_FIXTURE_TRACK]: "1.6.0",
      [SECONDARY_FIXTURE_TRACK]: "1.6.0",
    };
    const first = await discover(original);
    assert.equal(sql("select count(*) from private.range_releases"), "0");
    assert.equal(sql("select count(*) from private.task_generations"), "0");
    await publish(first[PRIMARY_FIXTURE_TRACK]);

    const sources = process.env.AINIGMA_DEV_SUPABASE_DIR + "/sources";
    const primary = sources + "/http/challenge.toml";
    const secondary = sources + "/http-secondary/challenge.toml";
    const inactive = sources + "/http-secondary/inactive.toml";
    const restart = () =>
      podman("restart", "--time", "10", serviceContainer(project, "artifact-builder"));
    copyFileSync("cyber-range/tests/challenges/http/newer.toml", primary);
    renameSync(secondary, inactive);
    assert.deepEqual(await discover(original), first);
    restart();

    const next = await discover({ [PRIMARY_FIXTURE_TRACK]: "2.0.0" });
    assert.notEqual(first[PRIMARY_FIXTURE_TRACK], next[PRIMARY_FIXTURE_TRACK]);
    assert.equal(sql("select count(*) from private.range_releases"), "1");
    await publish(next[PRIMARY_FIXTURE_TRACK]);

    renameSync(primary, sources + "/http/inactive.toml");
    restart();
    assert.deepEqual(await discover({}), {});
    assert.equal(sql("select count(*) from private.range_releases"), "2");

    renameSync(sources + "/http/inactive.toml", primary);
    renameSync(inactive, secondary);
    restart();
    assert.deepEqual(await discover({ ...original, [PRIMARY_FIXTURE_TRACK]: "2.0.0" }), {
      ...first,
      ...next,
    });
    assert.equal(sql("select count(*) from private.range_releases"), "2");
    assert.equal(sql("select count(*) from private.task_generations"), "0");

    // A real replacement takes the same login. The old supervisor must yield.
    const builder = serviceContainer(project, "artifact-builder");
    const generation = () =>
      sql(
        "select current_process_generation from private.worker_hosts where worker_kind = 'artifact_builder'",
      );
    const previous = generation();
    podman(
      "exec",
      "--env",
      "AINIGMA_ARTIFACT_BUILDER_ONCE=1",
      builder,
      "/usr/local/bin/ainigma-dev",
      "artifact-builder",
    );
    const replacement = generation();
    assert.notEqual(replacement, previous);
    await waitFor(
      () => podman("inspect", "--format", "{{.State.Status}}", builder) === "exited",
      "superseded builder to exit",
      20_000,
    );
    assert.equal(podman("inspect", "--format", "{{.State.ExitCode}}", builder), "0");
    assert.equal(generation(), replacement);
  },
);
