import { readdir } from "node:fs/promises";
import { join, relative } from "node:path";

import {
  projectPathSchema,
  type DependencyDefinition,
  type DependencyDefinitionKind,
  type DependencyInventory,
  type DependencyInventoryAbnormality,
  type PackageManager,
  type ProjectPath,
} from "../domain/dependency-update.ts";
import { configuredResolutionRoots, readDependencyInventoryConfig } from "./config.ts";

const ignoredDirectoryNames = new Set([".git", "node_modules", "target", "vendor", ".cache"]);

const recognizedDefinitions = new Map<string, readonly [DependencyDefinitionKind, PackageManager]>([
  ["package.json", ["node.manifest", "npm"]],
  ["package-lock.json", ["node.lockfile", "npm"]],
  ["Cargo.toml", ["cargo.manifest", "cargo"]],
  ["Cargo.lock", ["cargo.lockfile", "cargo"]],
  ["deno.json", ["deno.manifest", "deno"]],
  ["deno.jsonc", ["deno.manifest", "deno"]],
  ["deno.lock", ["deno.lockfile", "deno"]],
  ["flake.nix", ["nix.manifest", "nix"]],
  ["flake.lock", ["nix.lockfile", "nix"]],
]);

function projectPath(rootDirectory: string, absolutePath: string): ProjectPath {
  return projectPathSchema.parse(relative(rootDirectory, absolutePath) || ".");
}

function definitionKind(
  manager: PackageManager,
  role: "manifest" | "lockfile",
): DependencyDefinitionKind {
  switch (manager) {
    case "npm":
      return role === "manifest" ? "node.manifest" : "node.lockfile";
    case "cargo":
      return role === "manifest" ? "cargo.manifest" : "cargo.lockfile";
    case "deno":
      return role === "manifest" ? "deno.manifest" : "deno.lockfile";
    case "nix":
      return role === "manifest" ? "nix.manifest" : "nix.lockfile";
  }
}

type ConfiguredDefinition = {
  readonly path: ProjectPath;
  readonly role: "manifest" | "lockfile";
};

function configuredDefinitions(resolutionRoot: {
  readonly manifest: ProjectPath;
  readonly lockfile?: ProjectPath | undefined;
  readonly memberManifests: readonly ProjectPath[];
}): readonly ConfiguredDefinition[] {
  const definitions: ConfiguredDefinition[] = [{ path: resolutionRoot.manifest, role: "manifest" }];
  if (resolutionRoot.lockfile !== undefined) {
    definitions.push({ path: resolutionRoot.lockfile, role: "lockfile" });
  }
  definitions.push(
    ...resolutionRoot.memberManifests.map((path): ConfiguredDefinition => ({
      path,
      role: "manifest",
    })),
  );
  return definitions;
}

async function scanDefinitions(
  rootDirectory: string,
  directory = rootDirectory,
): Promise<DependencyDefinition[]> {
  const entries = await readdir(directory, { withFileTypes: true });
  const definitions: DependencyDefinition[] = [];
  for (const entry of entries) {
    const absolutePath = join(directory, entry.name);
    if (entry.isDirectory()) {
      if (!ignoredDirectoryNames.has(entry.name)) {
        definitions.push(...(await scanDefinitions(rootDirectory, absolutePath)));
      }
      continue;
    }
    if (!entry.isFile()) continue;
    const definition = recognizedDefinitions.get(entry.name);
    if (definition !== undefined) {
      definitions.push({
        path: projectPath(rootDirectory, absolutePath),
        kind: definition[0],
        manager: definition[1],
      });
    }
  }
  return definitions;
}

export async function discoverDependencyInventory(
  rootDirectory: string,
): Promise<DependencyInventory> {
  const [config, definitions] = await Promise.all([
    readDependencyInventoryConfig(rootDirectory),
    scanDefinitions(rootDirectory),
  ]);
  const definitionsByPath = new Map(definitions.map((definition) => [definition.path, definition]));
  const abnormalities: DependencyInventoryAbnormality[] = [];
  const ownedPaths = new Set<ProjectPath>();

  for (const resolutionRoot of config.resolutionRoots) {
    for (const { path, role } of configuredDefinitions(resolutionRoot)) {
      ownedPaths.add(path);
      const definition = definitionsByPath.get(path);
      if (definition === undefined) {
        abnormalities.push({
          kind: "configuration.definition.missing",
          path,
          message: `Configured dependency definition does not exist: ${path}`,
        });
      } else if (definition.manager !== resolutionRoot.manager) {
        abnormalities.push({
          kind: "configuration.definition.manager-mismatch",
          path,
          configuredManager: resolutionRoot.manager,
          detectedManager: definition.manager,
          message: `Configured ${resolutionRoot.manager} resolution root owns ${path}, which is a ${definition.manager} definition.`,
        });
      } else {
        const expectedKind = definitionKind(resolutionRoot.manager, role);
        if (definition.kind !== expectedKind) {
          abnormalities.push({
            kind: "configuration.definition.kind-mismatch",
            path,
            expectedKind,
            detectedKind: definition.kind,
            message: `Configured ${role} has the wrong dependency definition kind: ${path}.`,
          });
        }
      }
    }
  }

  return {
    resolutionRoots: configuredResolutionRoots(config),
    untracked: definitions.filter((definition) => !ownedPaths.has(definition.path)),
    abnormalities,
  };
}
