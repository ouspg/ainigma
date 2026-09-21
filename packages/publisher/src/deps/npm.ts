import { readFile } from "node:fs/promises";
import { join } from "node:path";

import { z } from "zod";

import type {
  CandidateRejectionDiagnostic,
  DependencyAdapter,
  DependencyCandidateProbe,
  DependencyInspection,
  DependencyInspectionRequest,
  DependencyProject,
  DependencyUpdate,
  ManagerFailure,
  ManagerOutput,
  ProcessResult,
} from "../domain/dependency-update.ts";
import { packageNameSchema } from "../domain/dependency-update.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  invalidManagerOutput,
  managerFailed,
  managerOutput,
  managerUnavailable,
} from "./manager-failure.ts";
import { runResolutionProbe } from "./probe.ts";
import { dependencyVersions } from "./versions.ts";

const dependencySectionSchema = z.record(z.string().min(1), z.string());
const packageManifestSchema = z.object({
  name: z.string().min(1),
  dependencies: dependencySectionSchema.optional(),
  devDependencies: dependencySectionSchema.optional(),
  optionalDependencies: dependencySectionSchema.optional(),
  peerDependencies: dependencySectionSchema.optional(),
});
const outdatedEntrySchema = z.object({
  current: z.string().min(1).optional(),
  wanted: z.string().min(1).optional(),
  latest: z.string().min(1).optional(),
  dependent: z.union([z.string(), z.array(z.string())]).optional(),
});
const outdatedSchema = z.record(
  z.string().min(1),
  z.union([outdatedEntrySchema, z.array(outdatedEntrySchema)]),
);
const npmErrorSchema = z.object({
  error: z.object({
    code: z.string().optional(),
    summary: z.string().min(1),
    detail: z.string().optional(),
  }),
});

type OutdatedEntry = z.output<typeof outdatedEntrySchema>;
type NpmProject = {
  readonly project: DependencyProject;
  readonly packageName: string;
  readonly dependencyNames: readonly string[];
};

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

function explainNpmProbe(probe: DependencyCandidateProbe<"npm">): DependencyCandidateProbe<"npm"> {
  if (probe.kind !== "candidate.rejected") return probe;
  return { ...probe, diagnostic: npmRejectionDiagnostic(probe.stdout) };
}

async function npmProjects(
  repositoryRoot: string,
  projects: readonly DependencyProject[],
): Promise<Result<readonly NpmProject[], ManagerFailure<"npm">>> {
  try {
    return ok(
      await Promise.all(
        projects.map(async (project) => {
          const source: unknown = JSON.parse(
            await readFile(join(repositoryRoot, project.manifest), "utf8"),
          );
          const manifest = packageManifestSchema.parse(source);
          return {
            project,
            packageName: manifest.name,
            dependencyNames: [
              ...new Set(
                [
                  manifest.dependencies,
                  manifest.devDependencies,
                  manifest.optionalDependencies,
                  manifest.peerDependencies,
                ].flatMap((section) => (section === undefined ? [] : Object.keys(section))),
              ),
            ],
          };
        }),
      ),
    );
  } catch (error: unknown) {
    return err(
      invalidManagerOutput(
        "npm",
        "npm",
        `Cannot read a configured npm package manifest: ${String(error)}`,
      ),
    );
  }
}

function dependents(entry: OutdatedEntry): readonly string[] {
  if (entry.dependent === undefined) return [];
  return typeof entry.dependent === "string" ? [entry.dependent] : entry.dependent;
}

function versionKey(entry: OutdatedEntry): string {
  return JSON.stringify([entry.current, entry.wanted, entry.latest]);
}

type EntryAssociation =
  | { readonly kind: "matched"; readonly entry: OutdatedEntry }
  | { readonly kind: "not-reported" }
  | { readonly kind: "ambiguous" };

function entryForProject(
  entries: readonly OutdatedEntry[],
  project: NpmProject,
  ownerCount: number,
): EntryAssociation {
  const matched = entries.filter((entry) =>
    dependents(entry).some((dependent) => projectForDependent([project], dependent).length > 0),
  );
  const hasDependentInformation = entries.some((entry) => dependents(entry).length > 0);
  if (matched.length === 0 && hasDependentInformation) return { kind: "not-reported" };
  if (matched.length === 0 && ownerCount > 1) return { kind: "ambiguous" };
  const candidates = matched.length > 0 ? matched : entries;
  const distinct = new Map(candidates.map((entry) => [versionKey(entry), entry]));
  const entry = distinct.values().next().value;
  return distinct.size === 1 && entry !== undefined
    ? { kind: "matched", entry }
    : { kind: "ambiguous" };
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
  request: DependencyInspectionRequest<"npm">,
  projects: readonly NpmProject[],
  result: Extract<ProcessResult, { readonly kind: "process.completed" }>,
): DependencyInspection<"npm"> {
  const source = result.stdout;
  let json: unknown;
  try {
    json = JSON.parse(source);
  } catch {
    return {
      updates: [],
      outputs: [],
      abnormalities: [
        invalidManagerOutput("npm", "npm", "npm outdated produced invalid JSON.", result),
      ],
    };
  }
  const parsed = outdatedSchema.safeParse(json);
  if (!parsed.success) {
    return {
      updates: [],
      outputs: [],
      abnormalities: [
        invalidManagerOutput(
          "npm",
          "npm",
          `npm outdated produced invalid JSON: ${parsed.error.message}`,
          result,
        ),
      ],
    };
  }
  const updates: DependencyUpdate<"npm">[] = [];
  const abnormalities: ManagerFailure<"npm">[] = [];
  for (const [packageName, rawEntries] of Object.entries(parsed.data)) {
    if (
      request.packageNames.length > 0 &&
      !request.packageNames.some((selected) => selected === packageName)
    )
      continue;
    const entries = Array.isArray(rawEntries) ? rawEntries : [rawEntries];
    const owners = projects.filter((project) => project.dependencyNames.includes(packageName));
    if (owners.length === 0) {
      const names = entries.flatMap(dependents);
      abnormalities.push(
        invalidManagerOutput(
          "npm",
          "npm",
          `npm outdated could not associate ${packageName} with a configured project (dependent: ${names.join(", ") || "none"}).`,
          result,
        ),
      );
      continue;
    }
    for (const owner of owners) {
      const association = entryForProject(entries, owner, owners.length);
      if (association.kind === "not-reported") continue;
      if (association.kind === "ambiguous") {
        abnormalities.push(
          invalidManagerOutput(
            "npm",
            "npm",
            `npm outdated reported conflicting versions of ${packageName} that could not be associated with ${owner.project.path}.`,
            result,
          ),
        );
        continue;
      }
      const entry = association.entry;
      const versions = dependencyVersions(entry.current, entry.wanted, entry.latest);
      updates.push({
        project: owner.project,
        resolutionRoot: request.resolutionRoot,
        packageName: packageNameSchema.parse(packageName),
        ...versions,
      });
    }
  }
  return { updates, outputs: [], abnormalities };
}

export function npmDependencyAdapter(repositoryRoot: string): DependencyAdapter<"npm"> {
  return {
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
      if (!projects.ok) {
        return { updates: [], outputs: [], abnormalities: [projects.error] };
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
          updates: [],
          outputs: [],
          abnormalities: [managerUnavailable("npm", "npm", result.message)],
        };
      }
      if (result.exitCode !== 0 && result.exitCode !== 1) {
        return {
          updates: [],
          outputs: [],
          abnormalities: [managerFailed("npm", "npm", "npm outdated failed.", result)],
        };
      }
      return normalizeOutdated(request, projects.value, result);
    },
    async apply(request, executor) {
      const updatesByProject = Map.groupBy(
        request.updates,
        (update) => update.dependency.project.path,
      );
      if (updatesByProject.size === 0) {
        return { performed: false, outputs: [], abnormalities: [] };
      }
      const outputs: ManagerOutput<"npm">[] = [];
      let performed = false;
      for (const [projectPath, updates] of updatesByProject) {
        const workspace =
          projectPath === request.resolutionRoot.path
            ? ["--workspaces=false"]
            : ["--workspace", projectPath];
        const invocation = {
          executable: "npm",
          arguments: [
            "install",
            ...updates.map((update) => `${update.dependency.packageName}@${update.target.version}`),
            ...workspace,
          ],
          cwd: request.resolutionRoot.path,
        };
        const result = await executor.run({
          ...invocation,
        });
        if (result.kind === "process.completed" && result.exitCode === 0) {
          performed = true;
          if (result.stdout.trim().length > 0 || result.stderr.trim().length > 0) {
            outputs.push(managerOutput("npm", "manifest.update", invocation, result));
          }
          continue;
        }
        const abnormality =
          result.kind === "process.unavailable"
            ? managerUnavailable("npm", "npm", result.message)
            : managerFailed("npm", "npm", "npm install failed.", result);
        return { performed, outputs, abnormalities: [abnormality] };
      }
      return { performed, outputs, abnormalities: [] };
    },
  };
}
