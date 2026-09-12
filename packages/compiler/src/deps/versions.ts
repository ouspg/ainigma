import type { DependencyClassification, DependencyVersions } from "../domain/dependency-update.ts";

export function classifyDependencyUpdate(versions: DependencyVersions): DependencyClassification {
  if (
    versions.current !== undefined &&
    versions.wanted !== undefined &&
    versions.current !== versions.wanted
  ) {
    return "compatible";
  }
  if (
    versions.current !== undefined &&
    versions.latest !== undefined &&
    versions.current !== versions.latest
  ) {
    return "major";
  }
  return "unknown";
}

export function hasMajorUpdate(versions: DependencyVersions): boolean {
  return (
    versions.latest !== undefined &&
    versions.latest !== versions.current &&
    versions.latest !== versions.wanted
  );
}
