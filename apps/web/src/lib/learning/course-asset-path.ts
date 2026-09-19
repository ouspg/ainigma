import type { AppPath } from "../routes";

/** Stable URL prefix for build-declared, anonymous course asset downloads. */
export const courseAssetUrlPrefix = "/course-assets/" as const;

export function courseAssetUrl(relativePath: string): AppPath {
  const segments = relativePath.split("/");
  if (
    relativePath === "" ||
    segments.some((segment) => segment === "" || segment === "." || segment === "..")
  ) {
    throw new Error(`Invalid course asset relative path: ${relativePath}`);
  }
  return `${courseAssetUrlPrefix}${segments.map(encodeURIComponent).join("/")}` as AppPath;
}
