import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { TestContext } from "node:test";
import {
  LocalWorkspace,
  type PulumiFn,
} from "@pulumi/pulumi/automation/index.js";

// Only isolated local backends and never the operator's selected stack.
export function testWorkspace(t: TestContext) {
  const directory = mkdtempSync(join(tmpdir(), "ainigma-pulumi-test-"));
  const cleanup = new AsyncDisposableStack();
  const defer = (action: () => unknown) =>
    cleanup.defer(async () => {
      await action();
    });
  t.after(async () => {
    // Runs every cleanup in reverse order; retain state if any cleanup fails.
    await cleanup.disposeAsync();
    rmSync(directory, { recursive: true, force: true });
  });
  const backend = join(directory, "state");
  mkdirSync(backend);
  const envVars = {
    PULUMI_BACKEND_URL: `file://${backend}`,
    PULUMI_CONFIG_PASSPHRASE: randomBytes(32).toString("hex"),
  };
  const cli = (...args: string[]) =>
    execFileSync("pulumi", args, {
      cwd: directory,
      env: { ...process.env, ...envVars },
      encoding: "utf8",
      stdio: "pipe",
    });
  const createStack = async (
    stackName: string,
    program: PulumiFn,
    beforeDestroy = () => {},
  ) => {
    const stack = await LocalWorkspace.createStack(
      { stackName, projectName: "ainigma-test", program },
      { workDir: directory, envVars },
    );
    defer(async () => {
      beforeDestroy();
      await stack.destroy();
      await stack.workspace.removeStack(stackName);
    });
    return stack;
  };
  return { directory, defer, cli, createStack };
}

export function createSopsTestKey(directory: string) {
  const key = join(directory, "age-key.txt");
  execFileSync("age-keygen", ["-o", key], { stdio: "pipe" });
  const recipient = readFileSync(key, "utf8").match(
    /# public key: (age\S+)/,
  )?.[1];
  if (!recipient) throw new Error("age-keygen did not emit a public key");
  return { key, recipient };
}
