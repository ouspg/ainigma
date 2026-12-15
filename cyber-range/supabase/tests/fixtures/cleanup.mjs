import assert from "node:assert/strict";
import { podman } from "../../../tests/podman.mjs";
import { setTimeout as sleep } from "node:timers/promises";
import { sql } from "./project.mjs";

// Wait for normal expiry and worker cleanup, including on test failure.
const deadline = performance.now() + 120_000;
while (
  sql(`select exists(select from private.range_runs where status = 'running')
  or exists(select from private.task_instances where state <> 'stopped');`) === "t"
) {
  if (performance.now() > deadline) throw new Error("Worker cleanup timed out");
  await sleep(1000);
}
for (const id of sql("select generation_id from private.task_generations;")
  .split("\n")
  .filter(Boolean)) {
  assert.match(id, /^[a-f0-9-]{36}$/);
  const images = podman(
    "image",
    "ls",
    "-aq",
    "--no-trunc",
    "--filter",
    "label=io.ainigma.generation=" + id,
  );
  for (const image of images.split("\n").filter(Boolean))
    podman("image", "rm", "--no-prune", image);
}
