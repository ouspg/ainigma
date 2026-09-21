import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vite-plus/test";

import type { ProcessExecutor } from "../domain/dependency-update.ts";
import { discoverDependencyInventory } from "./discovery.ts";

async function writeJson(path: string, value: unknown): Promise<void> {
  await writeFile(path, `${JSON.stringify(value)}\n`);
}

async function writeText(path: string): Promise<void> {
  await writeFile(path, "");
}

describe("dependency inventory discovery", () => {
  it("derives npm and Cargo workspace members from their configured roots", async () => {
    const root = await mkdtemp(join(tmpdir(), "ainigma-deps-"));
    try {
      await mkdir(join(root, "apps/web"), { recursive: true });
      await mkdir(join(root, "packages/publisher"), { recursive: true });
      await mkdir(join(root, "crates/ainigma"), { recursive: true });
      await mkdir(join(root, "untracked"), { recursive: true });
      await writeJson(join(root, "ainigma.dependencies.json"), {
        version: 1,
        resolutionRoots: [
          {
            id: "npm-workspace",
            manager: "npm",
            manifest: "package.json",
            lockfile: "package-lock.json",
          },
          {
            id: "cargo-workspace",
            manager: "cargo",
            manifest: "Cargo.toml",
            lockfile: "Cargo.lock",
          },
        ],
      });
      await writeJson(join(root, "package.json"), {
        name: "root",
        workspaces: ["apps/web", "packages/*"],
      });
      await writeJson(join(root, "apps/web/package.json"), { name: "web" });
      await writeJson(join(root, "packages/publisher/package.json"), { name: "publisher" });
      await writeJson(join(root, "untracked/package.json"), { name: "untracked" });
      await writeText(join(root, "package-lock.json"));
      await writeText(join(root, "Cargo.toml"));
      await writeText(join(root, "Cargo.lock"));
      await writeText(join(root, "crates/ainigma/Cargo.toml"));
      const executor: ProcessExecutor = {
        async run() {
          return {
            kind: "process.completed",
            exitCode: 0,
            stdout: JSON.stringify({
              packages: [
                {
                  id: "ainigma 0.1.0",
                  manifest_path: join(root, "crates/ainigma/Cargo.toml"),
                },
              ],
              workspace_members: ["ainigma 0.1.0"],
            }),
            stderr: "",
          };
        },
      };
      const inventory = await discoverDependencyInventory(root, executor);
      expect(inventory.abnormalities).toEqual([]);
      expect(
        inventory.resolutionRoots
          .find((resolutionRoot) => resolutionRoot.manager === "npm")
          ?.projects.map((project) => project.path),
      ).toEqual([".", "apps/web", "packages/publisher"]);
      expect(
        inventory.resolutionRoots
          .find((resolutionRoot) => resolutionRoot.manager === "cargo")
          ?.projects.map((project) => project.path),
      ).toEqual(["crates/ainigma"]);
      expect(inventory.untracked.map((definition) => definition.path)).toEqual([
        "untracked/package.json",
      ]);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
});
