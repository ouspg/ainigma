import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
import { sql } from "../supabase/tests/fixtures/project.mjs";
import { loginOperator, waitFor } from "./e2e/range-http.mjs";

const project = process.env.AINIGMA_DEV_SUPABASE_DIR;
const credential = (file) =>
  readFileSync(join(process.env.AINIGMA_DEV_CREDENTIALS_DIR, file), "utf8").trim();

function git(directory, ...args) {
  return execFileSync(process.env.RANGE_TEST_GIT, ["-C", directory, ...args], {
    encoding: "utf8",
    timeout: 10_000,
  }).trim();
}

function service(name, options) {
  const child = spawn(join(process.env.CARGO_TARGET_DIR, "debug", name), [], {
    stdio: "ignore",
    env: { PATH: process.env.PATH, ...options },
  });
  const result = once(child, "exit");
  const running = () => child.exitCode === null && child.signalCode === null;
  return {
    running,
    async stop() {
      if (running()) child.kill("SIGTERM");
      await result;
    },
  };
}

function builder(root) {
  return service("ainigma-artifact-builder", {
    PATH: dirname(process.env.RANGE_TEST_GIT),
    DATABASE_URL: `postgresql://ainigma_artifact_builder_dev:${credential("builder/password")}@127.0.0.1:58322/postgres`,
    AINIGMA_CHALLENGE_ROOT: root,
    FLAG_SALT: credential("builder/salt"),
    PEPPER_KEY_ID: credential("builder/pepper"),
    WORKDIR: join(project, "history-builds"),
  });
}

test(
  "a live builder restores historical eligibility when the pinned commit becomes available",
  {
    timeout: 100_000,
  },
  async () => {
    const repo = join(project, "sources");
    git(repo, "init", "--initial-branch=main");
    git(repo, "config", "user.name", "Ainigma fixture");
    git(repo, "config", "user.email", "fixture@ainigma.invalid");
    git(repo, "config", "core.hooksPath", "/dev/null");
    git(repo, "add", ".");
    git(repo, "commit", "-m", "Original fixture");
    const original = git(repo, "rev-parse", "HEAD");

    const api = service("ainigma-range-api", {
      RANGE_DATABASE_URL: `postgresql://ainigma_range_api_dev:${credential("api/password")}@127.0.0.1:58322/postgres`,
      RANGE_ORIGIN: process.env.RANGE_ORIGIN,
      RANGE_LISTEN: process.env.RANGE_LISTEN,
      RANGE_SUPABASE_URL: process.env.RANGE_SUPABASE_URL,
      RANGE_PUBLISHABLE_KEY: process.env.RANGE_PUBLISHABLE_KEY,
    });
    let worker = builder(repo);
    try {
      await waitFor(
        async () => {
          if (!api.running()) throw new Error("Isolated API exited during startup");
          const reply = await fetch(process.env.RANGE_ORIGIN + "/v1/session", {
            signal: AbortSignal.timeout(1000),
          }).catch(() => undefined);
          return reply?.status === 401;
        },
        "isolated API",
        10_000,
      );
      const { call } = await loginOperator();
      const manifest = async (revision) =>
        (await call("challenges")).manifests.find(
          (item) => item.track_key === "local-fixture" && item.source_revision === revision,
        );

      const source = await waitFor(
        () => manifest(original),
        "original commit registration",
        15_000,
      );
      const { release_id } = await call("publish-selection", {
        manifest_digest: source.manifest_digest,
        task_keys: ["fixture-answer"],
      });
      const ready = () =>
        sql("select private.range_release_registered(:'release'::uuid)", {
          release: release_id,
        }) === "t";
      assert(ready());
      await worker.stop();

      const contract = join(repo, "http/challenge.toml");
      writeFileSync(
        contract,
        readFileSync(contract, "utf8").replace('version = "1.6.0"', 'version = "1.6.1"'),
      );
      appendFileSync(join(repo, "http/Containerfile"), "\n# Second fixture revision\n");
      git(repo, "add", ".");
      git(repo, "commit", "-m", "Second fixture");
      const latest = git(repo, "rev-parse", "HEAD");
      const clone = join(project, "shallow-history");
      git(repo, "clone", "--depth=1", "--no-tags", pathToFileURL(repo).href, clone);

      worker = builder(clone);
      await waitFor(() => manifest(latest), "current commit registration", 15_000);
      const processGeneration = () =>
        sql(`
      select current_process_generation
      from private.worker_hosts where database_login_role = 'ainigma_artifact_builder_dev'
    `);
      const generation = processGeneration();
      assert(!ready(), "a shallow clone cannot attest to a commit it lacks");

      git(clone, "fetch", "--no-tags", "origin", original);
      await waitFor(ready, "historical source recovery", 35_000);
      assert(worker.running());
      assert.equal(
        processGeneration(),
        generation,
        "recovering history does not replace the worker process",
      );
      assert.equal(git(clone, "rev-parse", "HEAD"), latest);
      assert(await manifest(latest));
      assert.equal(
        await manifest(original),
        undefined,
        "history is separate from the current catalog",
      );
      assert.equal(sql("select count(*) from private.task_generation_operations"), "0");
      await call("logout", {});
    } finally {
      await Promise.all([worker.stop(), api.stop()]);
    }
  },
);
