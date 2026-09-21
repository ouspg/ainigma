import type { AppPath } from "../routes";

/** Stable URL prefix for build-declared, anonymous course asset downloads. */
export const courseAssetUrlPrefix = "/course-assets/" as const;
/** Stable URL prefix for build-generated, anonymous source previews. */
export const courseFilePreviewUrlPrefix = "/course-file-previews/" as const;

function encodedCoursePath(prefix: string, relativePath: string): AppPath {
  const segments = relativePath.split("/");
  if (
    relativePath === "" ||
    segments.some((segment) => segment === "" || segment === "." || segment === "..")
  ) {
    throw new Error(`Invalid course asset relative path: ${relativePath}`);
  }
  return `${prefix}${segments.map(encodeURIComponent).join("/")}` as AppPath;
}

export function courseAssetUrl(relativePath: string): AppPath {
  return encodedCoursePath(courseAssetUrlPrefix, relativePath);
}

export function courseFilePreviewUrl(relativePath: string): AppPath {
  return encodedCoursePath(courseFilePreviewUrlPrefix, relativePath);
}
