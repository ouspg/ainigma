import { z } from "zod";

export const projectPathSchema = z
  .string()
  .min(1, "The project path is empty.")
  .refine((value) => !value.includes("\0"), "The project path contains a NUL byte.")
  .refine(
    (value) => !value.startsWith("/") && !value.split("/").includes(".."),
    "The project path must stay within the repository.",
  )
  .brand<"ProjectPath">();

export type ProjectPath = z.output<typeof projectPathSchema>;

export const packageManagerSchema = z.enum(["npm", "cargo", "deno", "nix"]);
export type PackageManager = z.output<typeof packageManagerSchema>;

export type DependencyDefinitionKind =
  | "node.manifest"
  | "node.lockfile"
  | "cargo.manifest"
  | "cargo.lockfile"
  | "deno.manifest"
  | "deno.lockfile"
  | "nix.manifest"
  | "nix.lockfile";

export type DependencyDefinition = {
  readonly path: ProjectPath;
  readonly kind: DependencyDefinitionKind;
  readonly manager: PackageManager;
};

export type DependencyInventory = {
  readonly resolutionRoots: readonly DependencyResolutionRoot[];
  readonly untracked: readonly DependencyDefinition[];
  readonly abnormalities: readonly DependencyInventoryAbnormality[];
};

export type DependencyInventoryAbnormality =
  | {
      readonly kind: "configuration.definition.missing";
      readonly path: ProjectPath;
      readonly message: string;
    }
  | {
      readonly kind: "configuration.definition.manager-mismatch";
      readonly path: ProjectPath;
      readonly configuredManager: PackageManager;
      readonly detectedManager: PackageManager;
      readonly message: string;
    }
  | {
      readonly kind: "configuration.definition.kind-mismatch";
      readonly path: ProjectPath;
      readonly expectedKind: DependencyDefinitionKind;
      readonly detectedKind: DependencyDefinitionKind;
      readonly message: string;
    };

export type DependencyClassification = "compatible" | "major" | "unknown" | "inspection-failed";

export type DependencyVersions = {
  readonly current: string | undefined;
  readonly wanted: string | undefined;
  readonly latest: string | undefined;
};

export type DependencyVersionSource =
  | { readonly kind: "registry" }
  | { readonly kind: "lockfile"; readonly reason: string }
  | { readonly kind: "reference"; readonly reason: string };

export type DependencyUpdate = {
  readonly project: DependencyProject;
  readonly resolutionRoot: DependencyResolutionRoot;
  readonly manager: PackageManager;
  readonly packageName: string;
  readonly versions: DependencyVersions;
  readonly versionSource: DependencyVersionSource;
  readonly classification: DependencyClassification;
  readonly manifest: ProjectPath;
  readonly lockfile: ProjectPath | undefined;
};

export type DependencyProject = {
  readonly path: ProjectPath;
  readonly manager: PackageManager;
  readonly manifest: ProjectPath;
};

export type DependencyResolutionRoot = {
  readonly id: string;
  readonly path: ProjectPath;
  readonly manager: PackageManager;
  readonly manifest: ProjectPath;
  readonly lockfile: ProjectPath | undefined;
  readonly projects: readonly DependencyProject[];
};

export type DependencyInspectionRequest = {
  readonly resolutionRoot: DependencyResolutionRoot;
  readonly packageNames: readonly string[];
};

export type DependencyUpdatePlan = {
  readonly includeCompatible: boolean;
  readonly approvedMajorUpdates: readonly DependencyUpdateSelection[];
};

export type DependencyUpdateSelection = {
  readonly resolutionRootId: string;
  readonly projectPath: ProjectPath;
  readonly packageName: string;
  readonly candidateVersion: string;
};

export function majorUpdateSelection(update: DependencyUpdate): DependencyUpdateSelection {
  const candidateVersion = update.versions.latest;
  if (candidateVersion === undefined) {
    throw new Error(`Dependency update has no candidate version: ${update.packageName}`);
  }
  return {
    resolutionRootId: update.resolutionRoot.id,
    projectPath: update.project.path,
    packageName: update.packageName,
    candidateVersion,
  };
}

export type ManagerFailure =
  | {
      readonly kind: "manager.unavailable";
      readonly manager: PackageManager;
      readonly executable: string;
      readonly message: string;
    }
  | {
      readonly kind: "manager.failed";
      readonly manager: PackageManager;
      readonly executable: string;
      readonly exitCode: number | null;
      readonly stdout: string;
      readonly stderr: string;
      readonly message: string;
    }
  | {
      readonly kind: "manager.output.invalid";
      readonly manager: PackageManager;
      readonly executable: string;
      readonly message: string;
      readonly stdout: string;
      readonly stderr: string;
    }
  | {
      readonly kind: "manager.capability.unavailable";
      readonly manager: PackageManager;
      readonly capability: "inspect" | "probe" | "update";
      readonly message: string;
    };

export type DependencyCandidateProbeRequest = {
  readonly resolutionRoot: DependencyResolutionRoot;
  readonly project: DependencyProject;
  readonly packageName: string;
  readonly candidateVersion: string;
};

export type CandidateRejectionDiagnostic =
  | { readonly kind: "none" }
  | {
      readonly kind: "manager";
      readonly code: string | undefined;
      readonly summary: string;
      readonly detail: string | undefined;
    };

export type DependencyCandidateProbe =
  | {
      readonly kind: "candidate.resolvable";
      readonly request: DependencyCandidateProbeRequest;
      readonly verification: "resolution-only" | "compiled";
    }
  | {
      readonly kind: "candidate.rejected";
      readonly request: DependencyCandidateProbeRequest;
      readonly exitCode: number;
      readonly stdout: string;
      readonly stderr: string;
      readonly diagnostic: CandidateRejectionDiagnostic;
    }
  | {
      readonly kind: "candidate.failed";
      readonly request: DependencyCandidateProbeRequest;
      readonly error: ManagerFailure;
    };

export type DependencyInspection = {
  readonly kind: "dependency-inspection";
  readonly updates: readonly DependencyUpdate[];
  readonly abnormalities: readonly ManagerFailure[];
};

export type DependencyUpdateRun = {
  readonly kind: "dependency-update-run";
  readonly before: DependencyInspection;
  readonly after: DependencyInspection;
  readonly abnormalities: readonly ManagerFailure[];
};

export type ProcessInvocation = {
  readonly executable: string;
  readonly arguments: readonly string[];
  readonly cwd: ProjectPath;
  readonly environment?: Readonly<Record<string, string | undefined>>;
};

export type ProcessResult =
  | {
      readonly kind: "process.completed";
      readonly exitCode: number;
      readonly stdout: string;
      readonly stderr: string;
    }
  | {
      readonly kind: "process.unavailable";
      readonly message: string;
    };

export type ProcessExecutor = {
  readonly run: (invocation: ProcessInvocation) => Promise<ProcessResult>;
};

export type InspectDependencies = (
  request: DependencyInspectionRequest,
  executor: ProcessExecutor,
) => Promise<DependencyInspection>;

export type ApplyDependencyUpdates = (
  request: {
    readonly resolutionRoot: DependencyResolutionRoot;
    readonly updates: readonly DependencyUpdate[];
  },
  executor: ProcessExecutor,
) => Promise<readonly ManagerFailure[]>;

export type ProbeDependencyCandidate = (
  request: DependencyCandidateProbeRequest,
  executor: ProcessExecutor,
) => Promise<DependencyCandidateProbe>;

export type NpmDependencyAdapter = {
  readonly manager: "npm";
  readonly inspect: InspectDependencies;
  readonly probe: ProbeDependencyCandidate;
  readonly apply: ApplyDependencyUpdates;
};

export type CargoDependencyAdapter = {
  readonly manager: "cargo";
  readonly inspect: InspectDependencies;
  readonly probe: ProbeDependencyCandidate;
  readonly apply: ApplyDependencyUpdates;
};

export type DependencyOutput = "human" | "json";

export const logLevelSchema = z.enum(["silent", "debug"]);
export type LogLevel = z.output<typeof logLevelSchema>;

export type DependencySelection = {
  readonly projects: readonly ProjectPath[];
  readonly managers: readonly PackageManager[];
};

export type DependencyCheckCommand = {
  readonly kind: "deps.check";
  readonly selection: DependencySelection;
  readonly probeMajor: boolean;
  readonly output: DependencyOutput;
  readonly logLevel: LogLevel | undefined;
};

export type MajorUpdateApproval =
  | { readonly kind: "none" }
  | { readonly kind: "interactive" }
  | { readonly kind: "packages"; readonly packageNames: readonly string[] };

export type DependencyUpdateCommand = {
  readonly kind: "deps.update";
  readonly selection: DependencySelection;
  readonly majorUpdateApproval: MajorUpdateApproval;
  readonly packageNames: readonly string[];
  readonly output: DependencyOutput;
  readonly logLevel: LogLevel | undefined;
};

export type DependencyCommand = DependencyCheckCommand | DependencyUpdateCommand;

export function dependencyCheckCommand(
  selection: DependencySelection,
  probeMajor: boolean,
  output: DependencyOutput,
  logLevel: LogLevel | undefined,
): DependencyCheckCommand {
  return { kind: "deps.check", selection, probeMajor, output, logLevel };
}

export function dependencyUpdateCommand(
  selection: DependencySelection,
  majorUpdateApproval: MajorUpdateApproval,
  packageNames: readonly string[],
  output: DependencyOutput,
  logLevel: LogLevel | undefined,
): DependencyUpdateCommand {
  return { kind: "deps.update", selection, majorUpdateApproval, packageNames, output, logLevel };
}
