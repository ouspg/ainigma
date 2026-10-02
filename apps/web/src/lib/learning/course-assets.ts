import type { AppPath } from "../routes";
import { courseAssetUrlPrefix, courseFilePreviewUrlPrefix } from "./course-asset-path";
import { COURSE_FILE_PREVIEW_LOADERS } from "./generated/course-file-previews";
import { COURSE_ASSIGNMENT_FILES } from "./generated/course-files";
import type { CourseFile } from "./course-files";

const assetsByUrl = new Map<AppPath, CourseFile>(
  Object.values(COURSE_ASSIGNMENT_FILES)
    .flat()
    .map((file) => [file.url, file]),
);
const previewLoadersByUrl = new Map<string, () => Promise<string>>(
  Object.entries(COURSE_FILE_PREVIEW_LOADERS),
);

export function courseAssetErrorResponse(status: 404 | 500): Response {
  return new Response(status === 404 ? "Not Found" : "Internal Server Error", {
    status,
    headers: {
      "Content-Security-Policy": "default-src 'none'; sandbox",
      "Content-Type": "text/plain; charset=utf-8",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

/** Resolve only a URL that the build-time course manifest explicitly declared. */
export function findCourseAsset(pathname: string): CourseFile | undefined {
  if (!pathname.startsWith(courseAssetUrlPrefix)) return undefined;
  return assetsByUrl.get(pathname as AppPath);
}

/** Resolve only a build-generated preview URL; the preview body is loaded lazily. */
export function findCourseFilePreview(pathname: string): (() => Promise<string>) | undefined {
  if (!pathname.startsWith(courseFilePreviewUrlPrefix)) return undefined;
  return previewLoadersByUrl.get(pathname);
}

/** Return the build-generated authored path, after checking its structure. */
export function courseAssetSourcePath(file: CourseFile): string {
  const relativePath = file.sourcePath;
  const segments = relativePath.split("/");
  if (
    segments.length < 4 ||
    !relativePath ||
    segments[2] !== "assets" ||
    segments.some((segment) => segment === "" || segment === "." || segment === "..")
  ) {
    throw new Error(`Invalid generated course asset source path: ${file.sourcePath}`);
  }
  return relativePath;
}

function safeAsciiFilename(name: string): string {
  const value = name
    .replace(/[\\/\r\n"]/g, "_")
    .replace(/[^\x20-\x7e]/g, "_")
    .trim();
  return value || "download";
}

/** Headers that make an anonymous course asset a download, never an inline document. */
export function courseAssetResponseHeaders(name: string, sizeBytes: number): Headers {
  const sanitizedName = name.replace(/[\r\n]/g, "_");
  const encodedName = encodeURIComponent(sanitizedName);
  return new Headers({
    "Cache-Control": "public, max-age=300, must-revalidate",
    "Content-Disposition": `attachment; filename="${safeAsciiFilename(name)}"; filename*=UTF-8''${encodedName}`,
    "Content-Length": String(sizeBytes),
    "Content-Security-Policy": "default-src 'none'; sandbox",
    "Content-Type": "application/octet-stream",
    "Cross-Origin-Resource-Policy": "same-origin",
    "X-Content-Type-Options": "nosniff",
    "X-Download-Options": "noopen",
  });
}

/** Headers for trusted, generated markup returned to the preview dialog. */
export function courseFilePreviewResponseHeaders(sizeBytes: number): Headers {
  return new Headers({
    "Cache-Control": "public, max-age=300, must-revalidate",
    "Content-Length": String(sizeBytes),
    "Content-Security-Policy": "default-src 'none'; sandbox",
    "Content-Type": "text/html; charset=utf-8",
    "Cross-Origin-Resource-Policy": "same-origin",
    "X-Content-Type-Options": "nosniff",
  });
}
