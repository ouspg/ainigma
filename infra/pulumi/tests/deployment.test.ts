import assert from "node:assert/strict";
import {
  chmodSync,
  existsSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
} from "node:fs";
import { dirname, join } from "node:path";
import test from "node:test";
import {
  createDeploymentInventory,
  deploymentStack,
  environmentForStack,
  serializeInventory,
  type DeploymentInventory,
} from "../src/deployment.ts";
import { configuredFlavor, validateVmBudget } from "../src/flavors.ts";
import { writeInventory } from "../scripts/write-deployment.ts";
import { testWorkspace } from "./workspace.ts";

const inventory: DeploymentInventory = {
  stack: "staging",
  frontPublicIpv4: "198.51.100.10",
  dataPrivateIpv4: "10.0.0.3",
  workerPrivateIpv4: "10.0.0.4",
};

void test("reviewed stacks derive environment and version; serialization excludes unrelated fields", () => {
  for (const stack of ["staging", "production"] as const) {
    assert.equal(deploymentStack(stack), stack);
    assert.equal(environmentForStack(stack), stack);
  }
  assert.throws(
    () => deploymentStack("prodution"),
    /Unsupported deployment stack/,
  );
  assert.deepEqual(
    JSON.parse(
      serializeInventory({
        ...inventory,
        ...{
          password: "not-for-nix",
          environment: "production",
          schemaVersion: 2,
        },
      }),
    ),
    { ...inventory, schemaVersion: 1, environment: "staging" },
  );
  for (const key of [
    "frontPublicIpv4",
    "dataPrivateIpv4",
    "workerPrivateIpv4",
  ] as const)
    assert.throws(
      () => serializeInventory({ ...inventory, [key]: "invalid" }),
      /invalid deployment IPv4/,
    );
});

void test("flavors are validated before calculating the host budget", () => {
  assert.equal(configuredFlavor("standard.small"), "standard.small");
  for (const value of ["typo", "toString"])
    assert.throws(() => configuredFlavor(value), /Cannot verify/);
  const flavors = {
    front: "standard.small",
    worker: "standard.small",
    supabase: "standard.large",
  } as const;
  assert.equal(validateVmBudget(flavors).cores, 8);
  assert.throws(
    () => validateVmBudget({ ...flavors, worker: "standard.large" }),
    /quota/,
  );
});

void test("writer replaces, preserves unchanged files and repairs missing files", (t) => {
  const { directory } = testWorkspace(t);
  const filename = join(directory, "deployments", "staging.json");
  writeInventory(filename, "first");
  const inode = statSync(filename).ino;
  writeInventory(filename, "first");
  assert.equal(statSync(filename).ino, inode);
  writeInventory(filename, "second");
  assert.equal(readFileSync(filename, "utf8"), "second");
  rmSync(filename);
  writeInventory(filename, "restored");
  assert.equal(readFileSync(filename, "utf8"), "restored");
  const parent = dirname(filename);
  chmodSync(parent, 0o500);
  try {
    assert.throws(() => writeInventory(filename, "failed"), { code: "EACCES" });
  } finally {
    chmodSync(parent, 0o700);
  }
  assert.deepEqual(readdirSync(parent), ["staging.json"]);
  assert.equal(readFileSync(filename, "utf8"), "restored");
});

void test(
  "inventory resource: preview, update, repair, environment isolation and retention",
  {
    skip: process.env["PULUMI_INTEGRATION_TESTS"] !== "1",
    timeout: 120_000,
  },
  async (t) => {
    const workspace = testWorkspace(t);
    const deployments = join(workspace.directory, "deployments");
    const filename = join(deployments, "staging.json");
    const productionFilename = join(deployments, "production.json");
    const production: DeploymentInventory = {
      ...inventory,
      stack: "production",
      workerPrivateIpv4: "10.1.0.4",
    };
    let current = inventory;
    const stack = await workspace.createStack("staging", async () => ({
      inventory: createDeploymentInventory(deployments, current).id,
    }));
    const productionStack = await workspace.createStack(
      "production",
      async () => ({
        inventory: createDeploymentInventory(deployments, production).id,
      }),
    );
    await stack.preview();
    await productionStack.preview();
    assert.ok(
      !existsSync(filename) && !existsSync(productionFilename),
      "preview must not write files",
    );
    await stack.up();
    await productionStack.up();
    assert.equal(readFileSync(filename, "utf8"), serializeInventory(current));
    const inode = statSync(filename).ino;
    await stack.up();
    assert.equal(
      statSync(filename).ino,
      inode,
      "unchanged inventory must not be rewritten",
    );
    current = { ...inventory, workerPrivateIpv4: "10.0.0.5" };
    await stack.preview();
    assert.equal(statSync(filename).ino, inode);
    await stack.up();
    assert.equal(readFileSync(filename, "utf8"), serializeInventory(current));
    rmSync(filename);
    await stack.up();
    assert.equal(readFileSync(filename, "utf8"), serializeInventory(current));
    assert.equal(
      readFileSync(productionFilename, "utf8"),
      serializeInventory(production),
    );
    await stack.destroy();
    await productionStack.destroy();
    assert.ok(
      existsSync(filename) && existsSync(productionFilename),
      "destroy must retain inventories",
    );
  },
);
