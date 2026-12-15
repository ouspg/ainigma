import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";

// Available to privileged integration tests only. Never mount this module or
// give access to the container engine in the public HTTP client.
export function podman(...args) {
  return execFileSync("podman", args, { encoding: "utf8", timeout: 15_000 }).trim();
}

export function serviceContainer(project, service) {
  assert.match(project, /^range-test-[0-9a-f]{16}$/);
  const id = podman(
    "ps",
    "--no-trunc",
    "--quiet",
    "--filter",
    "label=io.podman.compose.project=" + project,
    "--filter",
    "label=com.docker.compose.service=" + service,
  );
  assert.match(id, /^[a-f0-9]{64}$/, "Expected one running test service");
  return id;
}
