import { glob, readFile, readdir } from "node:fs/promises";
import { dirname, join, relative } from "node:path";

import { z } from "zod";

import {
  projectPathSchema,
  type DependencyDefinition,
  type DependencyDefinitionKind,
  type DependencyInventory,
  type DependencyInventoryAbnormality,
  type DependencyProject,
  type DependencyResolutionRoot,
  type PackageManager,
  type ProjectPath,
  type ProcessExecutor,
} from "../domain/dependency-update.ts";
import { readDependencyInventoryConfig, type DependencyInventoryConfig } from "./config.ts";

const ignoredDirectoryNames = new Set([".git", "node_modules", "target", "vendor", ".cache"]);
const cargoEnvironment = { RUSTC_WRAPPER: "" };

type ConfiguredRootConfig = DependencyInventoryConfig["resolutionRoots"][number];
type ConfiguredResolutionRoot<M extends PackageManager = PackageManager> = {
  readonly [Manager in M]: Omit<ConfiguredRootConfig, "manager"> & { readonly manager: Manager };
}[M];

type RecognizedDefinition<M extends PackageManager = PackageManager> = M extends PackageManager
  ? Omit<DependencyDefinition<M>, "path">
  : never;

const recognizedDefinitions = new Map<string, RecognizedDefinition>([
  ["package.json", { kind: "node.manifest", manager: "npm" }],
  ["package-lock.json", { kind: "node.lockfile", manager: "npm" }],
  ["Cargo.toml", { kind: "cargo.manifest", manager: "cargo" }],
  ["Cargo.lock", { kind: "cargo.lockfile", manager: "cargo" }],
  ["deno.json", { kind: "deno.manifest", manager: "deno" }],
  ["deno.jsonc", { kind: "deno.manifest", manager: "deno" }],
  ["deno.lock", { kind: "deno.lockfile", manager: "deno" }],
  ["flake.nix", { kind: "nix.manifest", manager: "nix" }],
  ["flake.lock", { kind: "nix.lockfile", manager: "nix" }],
]);

const npmWorkspaceSchema = z.union([
  z.array(projectPathSchema).readonly(),
  z
    .object({
      packages: z.array(projectPathSchema).readonly(),
    })
    .readonly(),
]);
const npmWorkspaceManifestSchema = z
  .object({
    workspaces: npmWorkspaceSchema.optional(),
  })
  .readonly();
const cargoMetadataSchema = z
  .object({
    packages: z
      .array(
        z
          .object({
            id: z.string().min(1),
            manifest_path: z.string().min(1),
          })
          .readonly(),
      )
      .readonly(),
    workspace_members: z.array(z.string().min(1)).readonly(),
  })
  .readonly();

function projectPath(rootDirectory: string, absolutePath: string): ProjectPath {
  return projectPathSchema.parse(relative(rootDirectory, absolutePath) || ".");
}

function projectPathForManifest(manifest: ProjectPath): ProjectPath {
  return projectPathSchema.parse(dirname(manifest) || ".");
}

function dependencyProject(manifest: ProjectPath): DependencyProject {
  return { path: projectPathForManifest(manifest), manifest };
}

function configuredRoot<M extends PackageManager>(
  resolutionRoot: ConfiguredRootConfig,
  manager: M,
): ConfiguredResolutionRoot<M> {
  return {
    id: resolutionRoot.id,
    manager,
    manifest: resolutionRoot.manifest,
    lockfile: resolutionRoot.lockfile,
  };
}

function dependencyResolutionRoot<M extends PackageManager>(
  { id, manager, manifest, lockfile }: ConfiguredResolutionRoot<M>,
  projects: readonly DependencyProject[],
): DependencyResolutionRoot<M> {
  return {
    id,
    path: projectPathForManifest(manifest),
    manager,
    manifest,
    lockfile: lockfile ?? undefined,
    projects,
  };
}

function joinProjectPath(root: ProjectPath, path: ProjectPath): ProjectPath {
  return projectPathSchema.parse(root === "." ? path : `${root}/${path}`);
}

function uniqueProjects(projects: readonly DependencyProject[]): readonly DependencyProject[] {
  return [...new Map(projects.map((project) => [project.manifest, project])).values()];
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

function configuredDefinitions(
  resolutionRoot: DependencyResolutionRoot,
): readonly ConfiguredDefinition[] {
  const definitions = new Map<ProjectPath, ConfiguredDefinition>();
  function add(path: ProjectPath | undefined, role: ConfiguredDefinition["role"]): void {
    if (path !== undefined) definitions.set(path, { path, role });
  }
  add(resolutionRoot.manifest, "manifest");
  add(resolutionRoot.lockfile, "lockfile");
  for (const project of resolutionRoot.projects) add(project.manifest, "manifest");
  return [...definitions.values()];
}

function workspacePatterns(workspaces: z.output<typeof npmWorkspaceSchema> | undefined) {
  if (workspaces === undefined) return [];
  return "packages" in workspaces ? workspaces.packages : workspaces;
}

function workspaceManifestPattern(pattern: ProjectPath): ProjectPath {
  return projectPathSchema.parse(
    pattern.endsWith("package.json") ? pattern : `${pattern}/package.json`,
  );
}

function hasGlobSyntax(path: ProjectPath): boolean {
  return /[*?[\]{}]/.test(path);
}

async function npmWorkspaceMemberManifests(
  rootDirectory: string,
  resolutionRoot: ConfiguredResolutionRoot<"npm">,
): Promise<readonly ProjectPath[]> {
  const source: unknown = JSON.parse(
    await readFile(join(rootDirectory, resolutionRoot.manifest), "utf8"),
  );
  const manifest = npmWorkspaceManifestSchema.parse(source);
  const rootPath = projectPathForManifest(resolutionRoot.manifest);
  const manifests: ProjectPath[] = [];
  for (const pattern of workspacePatterns(manifest.workspaces)) {
    if (pattern.startsWith("!")) continue;
    const manifestPattern = workspaceManifestPattern(pattern);
    if (!hasGlobSyntax(manifestPattern)) {
      manifests.push(joinProjectPath(rootPath, manifestPattern));
      continue;
    }
    for await (const match of glob(manifestPattern, {
      cwd: join(rootDirectory, rootPath),
      exclude: ["**/node_modules/**"],
    })) {
      manifests.push(joinProjectPath(rootPath, projectPathSchema.parse(match)));
    }
  }
  return [...new Set(manifests)].sort();
}

function cargoMetadataAbnormality(
  resolutionRoot: ConfiguredResolutionRoot<"cargo">,
  detail: string,
): DependencyInventoryAbnormality {
  return {
    kind: "configuration.workspace-members.unavailable",
    path: resolutionRoot.manifest,
    manager: resolutionRoot.manager,
    message: `Could not derive Cargo workspace members from ${resolutionRoot.manifest}: ${detail}`,
  };
}

async function cargoWorkspaceProjects(
  rootDirectory: string,
  resolutionRoot: ConfiguredResolutionRoot<"cargo">,
  executor: ProcessExecutor,
): Promise<{
  readonly projects: readonly DependencyProject[];
  readonly abnormalities: readonly DependencyInventoryAbnormality[];
}> {
  const result = await executor.run({
    executable: "cargo",
    arguments: ["metadata", "--format-version", "1", "--locked", "--no-deps"],
    cwd: projectPathForManifest(resolutionRoot.manifest),
    environment: cargoEnvironment,
  });
  if (result.kind === "process.unavailable") {
    return {
      projects: [],
      abnormalities: [cargoMetadataAbnormality(resolutionRoot, result.message)],
    };
  }
  if (result.exitCode !== 0) {
    return {
      projects: [],
      abnormalities: [cargoMetadataAbnormality(resolutionRoot, result.stderr || result.stdout)],
    };
  }
  let json: unknown;
  try {
    json = JSON.parse(result.stdout);
  } catch {
    json = undefined;
  }
  const parsed = cargoMetadataSchema.safeParse(json);
  if (!parsed.success) {
    return {
      projects: [],
      abnormalities: [cargoMetadataAbnormality(resolutionRoot, parsed.error.message)],
    };
  }
  const memberIds = new Set(parsed.data.workspace_members);
  return {
    projects: uniqueProjects(
      parsed.data.packages
        .filter((pkg) => memberIds.has(pkg.id))
        .map((pkg) => dependencyProject(projectPath(rootDirectory, pkg.manifest_path))),
    ),
    abnormalities: [],
  };
}

async function derivedProjects(
  rootDirectory: string,
  resolutionRoot: ConfiguredResolutionRoot,
  executor: ProcessExecutor,
): Promise<{
  readonly projects: readonly DependencyProject[];
  readonly abnormalities: readonly DependencyInventoryAbnormality[];
}> {
  switch (resolutionRoot.manager) {
    case "npm":
      try {
        return {
          projects: uniqueProjects([
            dependencyProject(resolutionRoot.manifest),
            ...(await npmWorkspaceMemberManifests(rootDirectory, resolutionRoot)).map(
              dependencyProject,
            ),
          ]),
          abnormalities: [],
        };
      } catch (error: unknown) {
        const detail = error instanceof Error ? error.message : String(error);
        return {
          projects: [dependencyProject(resolutionRoot.manifest)],
          abnormalities: [
            {
              kind: "configuration.workspace-members.unavailable",
              path: resolutionRoot.manifest,
              manager: resolutionRoot.manager,
              message: `Could not derive npm workspace members from ${resolutionRoot.manifest}: ${detail}`,
            },
          ],
        };
      }
    case "cargo":
      return cargoWorkspaceProjects(rootDirectory, resolutionRoot, executor);
    case "deno":
    case "nix":
      return { projects: [dependencyProject(resolutionRoot.manifest)], abnormalities: [] };
  }
}

async function expandedResolutionRoot(
  rootDirectory: string,
  resolutionRoot: ConfiguredRootConfig,
  executor: ProcessExecutor,
): Promise<{
  readonly resolutionRoot: DependencyResolutionRoot;
  readonly abnormalities: readonly DependencyInventoryAbnormality[];
}> {
  switch (resolutionRoot.manager) {
    case "npm": {
      const root = configuredRoot(resolutionRoot, "npm");
      const { projects, abnormalities } = await derivedProjects(rootDirectory, root, executor);
      return { resolutionRoot: dependencyResolutionRoot(root, projects), abnormalities };
    }
    case "cargo": {
      const root = configuredRoot(resolutionRoot, "cargo");
      const { projects, abnormalities } = await derivedProjects(rootDirectory, root, executor);
      return { resolutionRoot: dependencyResolutionRoot(root, projects), abnormalities };
    }
    case "deno": {
      const root = configuredRoot(resolutionRoot, "deno");
      const { projects, abnormalities } = await derivedProjects(rootDirectory, root, executor);
      return { resolutionRoot: dependencyResolutionRoot(root, projects), abnormalities };
    }
    case "nix": {
      const root = configuredRoot(resolutionRoot, "nix");
      const { projects, abnormalities } = await derivedProjects(rootDirectory, root, executor);
      return { resolutionRoot: dependencyResolutionRoot(root, projects), abnormalities };
    }
  }
}

function configuredRootDefinitions(resolutionRoot: {
  readonly manifest: ProjectPath;
  readonly lockfile?: ProjectPath | undefined;
}): readonly ConfiguredDefinition[] {
  const definitions: ConfiguredDefinition[] = [{ path: resolutionRoot.manifest, role: "manifest" }];
  if (resolutionRoot.lockfile !== undefined) {
    definitions.push({ path: resolutionRoot.lockfile, role: "lockfile" });
  }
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
      definitions.push({ path: projectPath(rootDirectory, absolutePath), ...definition });
    }
  }
  return definitions;
}

async function loadDependencyInventory(
  rootDirectory: string,
  executor: ProcessExecutor,
): Promise<DependencyInventory> {
  const [config, definitions] = await Promise.all([
    readDependencyInventoryConfig(rootDirectory),
    scanDefinitions(rootDirectory),
  ]);
  const expanded = await Promise.all(
    config.resolutionRoots.map((root) => expandedResolutionRoot(rootDirectory, root, executor)),
  );
  const resolutionRoots = expanded.map(({ resolutionRoot }) => resolutionRoot);
  const definitionsByPath = new Map(definitions.map((definition) => [definition.path, definition]));
  const abnormalities: DependencyInventoryAbnormality[] = expanded.flatMap(
    (root) => root.abnormalities,
  );
  const ownedPaths = new Set<ProjectPath>();

  for (const resolutionRoot of config.resolutionRoots) {
    for (const { path, role } of configuredRootDefinitions(resolutionRoot)) {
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
  for (const resolutionRoot of resolutionRoots) {
    for (const { path, role } of configuredDefinitions(resolutionRoot)) {
      ownedPaths.add(path);
      const definition = definitionsByPath.get(path);
      if (definition === undefined) continue;
      if (definition.manager !== resolutionRoot.manager) continue;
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

  return {
    resolutionRoots,
    untracked: definitions.filter((definition) => !ownedPaths.has(definition.path)),
    abnormalities,
  };
}

export async function discoverDependencyInventory(
  rootDirectory: string,
  executor: ProcessExecutor,
): Promise<DependencyInventory> {
  try {
    return await loadDependencyInventory(rootDirectory, executor);
  } catch (error: unknown) {
    const detail = error instanceof Error ? error.message : String(error);
    return {
      resolutionRoots: [],
      untracked: [],
      abnormalities: [
        { kind: "inventory.failed", message: `Dependency inventory discovery failed: ${detail}` },
      ],
    };
  }
}
