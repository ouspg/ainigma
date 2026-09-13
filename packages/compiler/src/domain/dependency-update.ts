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

export const resolutionRootIdSchema = z.string().min(1).brand<"DependencyResolutionRootId">();
type DependencyResolutionRootId = z.output<typeof resolutionRootIdSchema>;

export const packageManagerSchema = z.enum(["npm", "cargo", "deno", "nix"]);
export type PackageManager = z.output<typeof packageManagerSchema>;

type DependencyDefinitionKinds = {
  readonly npm: "node.manifest" | "node.lockfile";
  readonly cargo: "cargo.manifest" | "cargo.lockfile";
  readonly deno: "deno.manifest" | "deno.lockfile";
  readonly nix: "nix.manifest" | "nix.lockfile";
};

export type DependencyDefinition<M extends PackageManager = PackageManager> =
  M extends PackageManager
    ? {
        readonly path: ProjectPath;
        readonly kind: DependencyDefinitionKinds[M];
        readonly manager: M;
      }
    : never;

export type DependencyDefinitionKind = DependencyDefinition["kind"];

export type DependencyInventory = {
  readonly resolutionRoots: readonly DependencyResolutionRoot[];
  readonly untracked: readonly DependencyDefinition[];
  readonly abnormalities: readonly DependencyInventoryAbnormality[];
};

export type DependencyInventoryAbnormality = { readonly message: string } & (
  | { readonly kind: "inventory.failed" }
  | {
      readonly kind: "configuration.workspace-members.unavailable";
      readonly path: ProjectPath;
      readonly manager: PackageManager;
    }
  | {
      readonly kind: "configuration.definition.missing";
      readonly path: ProjectPath;
    }
  | {
      readonly kind: "configuration.definition.manager-mismatch";
      readonly path: ProjectPath;
      readonly configuredManager: PackageManager;
      readonly detectedManager: PackageManager;
    }
  | {
      readonly kind: "configuration.definition.kind-mismatch";
      readonly path: ProjectPath;
      readonly expectedKind: DependencyDefinitionKind;
      readonly detectedKind: DependencyDefinitionKind;
    }
);

export const packageNameSchema = z.string().min(1).brand<"PackageName">();
export type PackageName = z.output<typeof packageNameSchema>;

export const dependencyVersionSchema = z.string().min(1).brand<"DependencyVersion">();
export type DependencyVersion = z.output<typeof dependencyVersionSchema>;

export type DependencyCandidates =
  | { readonly kind: "compatible"; readonly compatible: DependencyVersion }
  | { readonly kind: "major"; readonly major: DependencyVersion }
  | {
      readonly kind: "compatible-and-major";
      readonly compatible: DependencyVersion;
      readonly major: DependencyVersion;
    }
  | { readonly kind: "unknown"; readonly reason: string };

export type DependencyUpdate<M extends PackageManager = PackageManager> = {
  readonly project: DependencyProject;
  readonly resolutionRoot: DependencyResolutionRoot<M>;
  readonly packageName: PackageName;
  readonly current: DependencyVersion | undefined;
  readonly candidates: DependencyCandidates;
};

export type DependencyProject = {
  readonly path: ProjectPath;
  readonly manifest: ProjectPath;
};

export type DependencyResolutionRoot<M extends PackageManager = PackageManager> = {
  readonly [Manager in M]: {
    readonly id: DependencyResolutionRootId;
    readonly path: ProjectPath;
    readonly manager: Manager;
    readonly manifest: ProjectPath;
    readonly lockfile: ProjectPath | undefined;
    readonly projects: readonly DependencyProject[];
  };
}[M];

export type DependencyInspectionRequest<M extends PackageManager = PackageManager> = {
  readonly resolutionRoot: DependencyResolutionRoot<M>;
  readonly packageNames: readonly PackageName[];
  readonly intent: "report" | "update";
};

export type DependencyCandidate =
  | { readonly kind: "compatible"; readonly version: DependencyVersion }
  | { readonly kind: "major"; readonly version: DependencyVersion };

export type PlannedDependencyUpdate<M extends PackageManager = PackageManager> = {
  readonly dependency: DependencyUpdate<M>;
  readonly target: DependencyCandidate;
};

export type ManagerFailure<M extends PackageManager = PackageManager> = {
  readonly manager: M;
  readonly message: string;
} & (
  | {
      readonly kind: "manager.unavailable";
      readonly executable: string;
    }
  | {
      readonly kind: "manager.failed";
      readonly executable: string;
      readonly exitCode: number;
      readonly stdout: string;
      readonly stderr: string;
    }
  | {
      readonly kind: "manager.output.invalid";
      readonly executable: string;
      readonly stdout: string;
      readonly stderr: string;
    }
  | {
      readonly kind: "manager.capability.unavailable";
      readonly capability: "inspect" | "probe" | "update";
    }
  | {
      readonly kind: "manager.update.incomplete";
      readonly project: ProjectPath;
      readonly packageName: PackageName;
      readonly expected: DependencyVersion;
      readonly actual: DependencyVersion | undefined;
    }
);

export type DependencyCandidateProbeRequest<M extends PackageManager = PackageManager> = {
  readonly resolutionRoot: DependencyResolutionRoot<M>;
  readonly project: DependencyProject;
  readonly packageName: PackageName;
  readonly candidateVersion: DependencyVersion;
};

export type CandidateRejectionDiagnostic =
  | { readonly kind: "none" }
  | {
      readonly kind: "manager";
      readonly code: string | undefined;
      readonly summary: string;
      readonly detail: string | undefined;
    };

export type DependencyCandidateProbe<M extends PackageManager = PackageManager> =
  | {
      readonly kind: "candidate.resolvable";
      readonly request: DependencyCandidateProbeRequest<M>;
      readonly verification: "resolution-only";
    }
  | {
      readonly kind: "candidate.rejected";
      readonly request: DependencyCandidateProbeRequest<M>;
      readonly exitCode: number;
      readonly stdout: string;
      readonly stderr: string;
      readonly diagnostic: CandidateRejectionDiagnostic;
    }
  | {
      readonly kind: "candidate.failed";
      readonly request: DependencyCandidateProbeRequest<M>;
      readonly error: ManagerFailure<M>;
    };

export type DependencyInspection<M extends PackageManager = PackageManager> = {
  readonly updates: readonly DependencyUpdate<M>[];
  readonly outputs: readonly ManagerOutput<M>[];
  readonly abnormalities: readonly ManagerFailure<M>[];
};

export type DependencyUpdateRun<M extends PackageManager = PackageManager> = {
  readonly planned: readonly PlannedDependencyUpdate<M>[];
  readonly before: DependencyInspection<M>;
  readonly after: DependencyInspection<M>;
  readonly outputs: readonly ManagerOutput<M>[];
  readonly abnormalities: readonly ManagerFailure<M>[];
};

type SupportedResolutionUpdate<M extends "npm" | "cargo"> = M extends PackageManager
  ? {
      readonly kind: "supported";
      readonly resolutionRoot: DependencyResolutionRoot<M>;
      readonly run: DependencyUpdateRun<M>;
    }
  : never;

export type DependencyResolutionUpdate =
  | SupportedResolutionUpdate<"npm" | "cargo">
  | {
      readonly kind: "unsupported";
      readonly resolutionRoot: DependencyResolutionRoot<"deno" | "nix">;
      readonly abnormalities: readonly ManagerFailure<"deno" | "nix">[];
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

export type ManagerOutput<M extends PackageManager = PackageManager> = {
  readonly manager: M;
  readonly operation: "manifest.update" | "lockfile.check" | "lockfile.update";
  readonly executable: string;
  readonly arguments: readonly string[];
  readonly cwd: ProjectPath;
  readonly stdout: string;
  readonly stderr: string;
};

export type DependencyApplication<M extends PackageManager = PackageManager> = {
  readonly performed: boolean;
  readonly outputs: readonly ManagerOutput<M>[];
  readonly abnormalities: readonly ManagerFailure<M>[];
};

export type DependencyAdapter<M extends PackageManager> = {
  readonly inspect: (
    request: DependencyInspectionRequest<M>,
    executor: ProcessExecutor,
  ) => Promise<DependencyInspection<M>>;
  readonly probe: (
    request: DependencyCandidateProbeRequest<M>,
    executor: ProcessExecutor,
  ) => Promise<DependencyCandidateProbe<M>>;
  readonly apply: (
    request: {
      readonly resolutionRoot: DependencyResolutionRoot<M>;
      readonly updates: readonly PlannedDependencyUpdate<M>[];
    },
    executor: ProcessExecutor,
  ) => Promise<DependencyApplication<M>>;
};

type DependencyOutput = "human" | "json";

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

export const packageNamesSchema = z.tuple([packageNameSchema], packageNameSchema).readonly();
type PackageNames = z.output<typeof packageNamesSchema>;

export type DependencyUpdateMode =
  | { readonly kind: "compatible.all" }
  | { readonly kind: "compatible.packages"; readonly packageNames: PackageNames }
  | { readonly kind: "major.interactive" }
  | { readonly kind: "major.packages"; readonly packageNames: PackageNames };

export type DependencyUpdateCommand = {
  readonly kind: "deps.update";
  readonly managers: readonly PackageManager[];
  readonly mode: DependencyUpdateMode;
  readonly output: DependencyOutput;
  readonly logLevel: LogLevel | undefined;
};

export type DependencyCommand = DependencyCheckCommand | DependencyUpdateCommand;
