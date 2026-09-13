import {
  dependencyVersionSchema,
  type DependencyCandidate,
  type DependencyCandidates,
  type DependencyUpdate,
  type DependencyVersion,
  type PackageManager,
} from "../domain/dependency-update.ts";

export function dependencyVersions(
  currentValue: string | undefined,
  wantedValue: string | undefined,
  latestValue: string | undefined,
): { readonly current: DependencyVersion | undefined; readonly candidates: DependencyCandidates } {
  const current =
    currentValue === undefined ? undefined : dependencyVersionSchema.parse(currentValue);
  const compatible =
    wantedValue === undefined || wantedValue === currentValue
      ? undefined
      : dependencyVersionSchema.parse(wantedValue);
  const major =
    latestValue === undefined || latestValue === currentValue || latestValue === wantedValue
      ? undefined
      : dependencyVersionSchema.parse(latestValue);
  if (compatible !== undefined && major !== undefined) {
    return { current, candidates: { kind: "compatible-and-major", compatible, major } };
  }
  if (compatible !== undefined) {
    return { current, candidates: { kind: "compatible", compatible } };
  }
  if (major !== undefined) return { current, candidates: { kind: "major", major } };
  return { current, candidates: { kind: "unknown", reason: "No candidate version was reported." } };
}

export function candidate<M extends PackageManager>(
  update: DependencyUpdate<M>,
  kind: DependencyCandidate["kind"],
): DependencyCandidate | undefined {
  switch (update.candidates.kind) {
    case "compatible":
      return kind === "compatible"
        ? { kind: "compatible", version: update.candidates.compatible }
        : undefined;
    case "major":
      return kind === "major" ? { kind: "major", version: update.candidates.major } : undefined;
    case "compatible-and-major":
      return kind === "compatible"
        ? { kind, version: update.candidates.compatible }
        : { kind, version: update.candidates.major };
    case "unknown":
      return undefined;
  }
}
