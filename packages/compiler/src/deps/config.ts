import { readFile } from "node:fs/promises";
import { dirname, join } from "node:path";

import { z } from "zod";

import {
  packageManagerSchema,
  projectPathSchema,
  type DependencyProject,
  type DependencyResolutionRoot,
  type ProjectPath,
} from "../domain/dependency-update.ts";

const configSchema = z
  .object({
    version: z.literal(1),
    resolutionRoots: z.array(
      z.object({
        id: z.string().min(1),
        manager: packageManagerSchema,
        path: projectPathSchema,
        manifest: projectPathSchema,
        lockfile: projectPathSchema.optional(),
        memberManifests: z.array(projectPathSchema).default([]),
      }),
    ),
  })
  .superRefine((config, context) => {
    const projectIds = new Set<string>();
    const definitionOwners = new Set<string>();
    for (const resolutionRoot of config.resolutionRoots) {
      if (projectIds.has(resolutionRoot.id)) {
        context.addIssue({
          code: "custom",
          message: `Duplicate dependency resolution-root id: ${resolutionRoot.id}`,
        });
      }
      projectIds.add(resolutionRoot.id);
      for (const path of [
        resolutionRoot.manifest,
        resolutionRoot.lockfile,
        ...resolutionRoot.memberManifests,
      ]) {
        if (path === undefined) continue;
        if (definitionOwners.has(path)) {
          context.addIssue({
            code: "custom",
            message: `Dependency definition is configured more than once: ${path}`,
          });
        }
        definitionOwners.add(path);
      }
    }
  });

export type DependencyInventoryConfig = z.output<typeof configSchema>;

export async function readDependencyInventoryConfig(
  rootDirectory: string,
): Promise<DependencyInventoryConfig> {
  const source: unknown = JSON.parse(
    await readFile(join(rootDirectory, "ainigma.dependencies.json"), "utf8"),
  );
  return configSchema.parse(source);
}

function projectPathForManifest(manifest: ProjectPath): ProjectPath {
  return projectPathSchema.parse(dirname(manifest) || ".");
}

function dependencyProject(
  manager: DependencyResolutionRoot["manager"],
  manifest: ProjectPath,
): DependencyProject {
  return { path: projectPathForManifest(manifest), manager, manifest };
}

export function configuredResolutionRoots(
  config: DependencyInventoryConfig,
): readonly DependencyResolutionRoot[] {
  return config.resolutionRoots.map(
    ({ id, path, manager, manifest, lockfile, memberManifests }) => ({
      id,
      path,
      manager,
      manifest,
      lockfile,
      projects: [
        dependencyProject(manager, manifest),
        ...memberManifests.map((memberManifest) => dependencyProject(manager, memberManifest)),
      ],
    }),
  );
}
