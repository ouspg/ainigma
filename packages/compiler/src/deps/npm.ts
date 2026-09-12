import { readFile } from "node:fs/promises";
import { join } from "node:path";

import { z } from "zod";

import type {
  CandidateRejectionDiagnostic,
  DependencyCandidateProbe,
  DependencyInspection,
  DependencyInspectionRequest,
  DependencyProject,
  DependencyUpdate,
  ManagerFailure,
  NpmDependencyAdapter,
  ProcessResult,
} from "../domain/dependency-update.ts";
import { runResolutionProbe } from "./probe.ts";
import { classifyDependencyUpdate } from "./versions.ts";

const packageManifestSchema = z.object({ name: z.string().min(1) });
const outdatedEntrySchema = z.object({
  current: z.string().optional(),
  wanted: z.string().optional(),
  latest: z.string().optional(),
  dependent: z.union([z.string(), z.array(z.string())]).optional(),
});
const outdatedSchema = z.record(
  z.string(),
  z.union([outdatedEntrySchema, z.array(outdatedEntrySchema)]),
);
const npmErrorSchema = z.object({
  error: z.object({
    code: z.string().optional(),
    summary: z.string().min(1),
    detail: z.string().optional(),
  }),
});

type NpmProject = { readonly project: DependencyProject; readonly packageName: string };

function npmRejectionDiagnostic(stdout: string): CandidateRejectionDiagnostic {
  let source: unknown;
  try {
    source = JSON.parse(stdout);
  } catch {
    return { kind: "none" };
  }
  const parsed = npmErrorSchema.safeParse(source);
  if (!parsed.success) return { kind: "none" };
  return {
    kind: "manager",
    code: parsed.data.error.code ?? undefined,
    summary: parsed.data.error.summary,
    detail: parsed.data.error.detail ?? undefined,
  };
}

function explainNpmProbe(probe: DependencyCandidateProbe): DependencyCandidateProbe {
  if (probe.kind !== "candidate.rejected") return probe;
  return { ...probe, diagnostic: npmRejectionDiagnostic(probe.stdout) };
}

function unavailable(message: string): ManagerFailure {
  return { kind: "manager.unavailable", manager: "npm", executable: "npm", message };
}

function failure(
  kind: "manager.failed" | "manager.output.invalid",
  message: string,
  result?: Extract<ProcessResult, { readonly kind: "process.completed" }>,
): ManagerFailure {
  return {
    kind,
    manager: "npm",
    executable: "npm",
    ...(result === undefined
      ? { exitCode: null, stdout: "", stderr: "" }
      : { exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr }),
    message,
  };
}

async function npmProjects(
  repositoryRoot: string,
  projects: readonly DependencyProject[],
): Promise<
  | { readonly kind: "projects"; readonly projects: readonly NpmProject[] }
  | { readonly kind: "failure"; readonly failure: ManagerFailure }
> {
  try {
    return {
      kind: "projects",
      projects: await Promise.all(
        projects.map(async (project) => {
          const source: unknown = JSON.parse(
            await readFile(join(repositoryRoot, project.manifest), "utf8"),
          );
          return { project, packageName: packageManifestSchema.parse(source).name };
        }),
      ),
    };
  } catch (error: unknown) {
    return {
      kind: "failure",
      failure: failure(
        "manager.output.invalid",
        `Cannot read a configured npm package manifest: ${String(error)}`,
      ),
    };
  }
}

function dependents(entry: z.output<typeof outdatedEntrySchema>): readonly string[] {
  if (entry.dependent === undefined) return [];
  return typeof entry.dependent === "string" ? [entry.dependent] : entry.dependent;
}

function projectForDependent(
  projects: readonly NpmProject[],
  dependent: string,
): readonly NpmProject[] {
  return projects.filter((project) => {
    const directoryName = project.project.path.split("/").at(-1);
    return (
      project.packageName === dependent ||
      project.project.path === dependent ||
      project.project.manifest === dependent ||
      directoryName === dependent ||
      `workspace:${project.project.path}` === dependent ||
      `file:${project.project.path}` === dependent ||
      (project.project.path === "." && dependent === "root")
    );
  });
}

function normalizeOutdated(
  request: DependencyInspectionRequest,
  projects: readonly NpmProject[],
  source: string,
): DependencyInspection {
  let json: unknown;
  try {
    json = JSON.parse(source);
  } catch {
    return {
      kind: "dependency-inspection",
      updates: [],
      abnormalities: [failure("manager.output.invalid", "npm outdated produced invalid JSON.")],
    };
  }
  const parsed = outdatedSchema.safeParse(json);
  if (!parsed.success) {
    return {
      kind: "dependency-inspection",
      updates: [],
      abnormalities: [
        failure(
          "manager.output.invalid",
          `npm outdated produced invalid JSON: ${parsed.error.message}`,
        ),
      ],
    };
  }
  const rootProject = projects.find(
    (project) => project.project.path === request.resolutionRoot.path,
  );
  const updates: DependencyUpdate[] = [];
  const abnormalities: ManagerFailure[] = [];
  for (const [packageName, rawEntries] of Object.entries(parsed.data)) {
    if (request.packageNames.length > 0 && !request.packageNames.includes(packageName)) continue;
    const entries = Array.isArray(rawEntries) ? rawEntries : [rawEntries];
    for (const entry of entries) {
      const names = dependents(entry);
      const affectedProjects =
        names.length === 0
          ? rootProject === undefined
            ? []
            : [rootProject]
          : names.flatMap((name) => projectForDependent(projects, name));
      if (affectedProjects.length === 0) {
        abnormalities.push(
          failure(
            "manager.output.invalid",
            `npm outdated could not associate ${packageName} with a configured project (dependent: ${names.join(", ") || "none"}).`,
          ),
        );
        continue;
      }
      for (const affectedProject of affectedProjects) {
        const versions = { current: entry.current, wanted: entry.wanted, latest: entry.latest };
        updates.push({
          project: affectedProject.project,
          resolutionRoot: request.resolutionRoot,
          manager: "npm",
          packageName,
          versions,
          versionSource: { kind: "registry" },
          classification: classifyDependencyUpdate(versions),
          manifest: affectedProject.project.manifest,
          lockfile: request.resolutionRoot.lockfile,
        });
      }
    }
  }
  return { kind: "dependency-inspection", updates, abnormalities };
}

export function npmDependencyAdapter(repositoryRoot: string): NpmDependencyAdapter {
  return {
    manager: "npm",
    async probe(request, executor) {
      const workspaceSelection =
        request.project.path === request.resolutionRoot.path
          ? ["--workspaces=false"]
          : ["--workspace", request.project.path];
      return explainNpmProbe(
        await runResolutionProbe(
          request,
          {
            executable: "npm",
            arguments: [
              "install",
              `${request.packageName}@${request.candidateVersion}`,
              ...workspaceSelection,
              "--dry-run",
              "--strict-peer-deps",
              "--ignore-scripts",
              "--json",
            ],
            cwd: request.resolutionRoot.path,
          },
          executor,
        ),
      );
    },
    async inspect(request, executor) {
      const projects = await npmProjects(repositoryRoot, request.resolutionRoot.projects);
      if (projects.kind === "failure") {
        return { kind: "dependency-inspection", updates: [], abnormalities: [projects.failure] };
      }
      const result = await executor.run({
        executable: "npm",
        arguments: [
          "outdated",
          ...request.packageNames,
          "--json",
          "--workspaces",
          "--include-workspace-root",
        ],
        cwd: request.resolutionRoot.path,
      });
      if (result.kind === "process.unavailable") {
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [unavailable(result.message)],
        };
      }
      if (result.exitCode !== 0 && result.exitCode !== 1) {
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [failure("manager.failed", "npm outdated failed.", result)],
        };
      }
      return normalizeOutdated(request, projects.projects, result.stdout || "{}");
    },
    async apply(request, executor) {
      const updatesByProject = Map.groupBy(request.updates, (update) => update.project.path);
      if (updatesByProject.size === 0) {
        return [];
      }
      for (const [projectPath, updates] of updatesByProject) {
        const workspace =
          projectPath === request.resolutionRoot.path
            ? ["--workspaces=false"]
            : ["--workspace", projectPath];
        const result = await executor.run({
          executable: "npm",
          arguments: [
            "install",
            ...updates.map((update) => {
              const version =
                update.classification === "major" ? update.versions.latest : update.versions.wanted;
              if (version === undefined) {
                throw new Error(
                  `Selected npm update has no candidate version: ${update.packageName}`,
                );
              }
              return `${update.packageName}@${version}`;
            }),
            ...workspace,
          ],
          cwd: request.resolutionRoot.path,
        });
        if (result.kind === "process.completed" && result.exitCode === 0) continue;
        const abnormality =
          result.kind === "process.unavailable"
            ? unavailable(result.message)
            : failure("manager.failed", "npm install failed.", result);
        return [abnormality];
      }
      return [];
    },
  };
}
