import { createReadStream } from "node:fs";
import { stat } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Readable } from "node:stream";
import type { APIRoute } from "astro";
import type { CourseFile } from "../../lib/learning/course-files";
import {
  courseAssetResponseHeaders,
  courseAssetErrorResponse,
  courseAssetSourcePath,
  findCourseAsset,
} from "../../lib/learning/course-assets";
import { courseAssetUrl } from "../../lib/learning/course-asset-path";
import { logEvent, logOperationError } from "../../lib/observability/log";

const developmentAssetRoot = fileURLToPath(new URL("../../../../../courses/", import.meta.url));

/** Production serves only the absolute root its wrapper configures, never a cwd-relative guess. */
function assetRoot(): string | null {
  if (import.meta.env.DEV) return developmentAssetRoot;
  const configured = process.env.AINIGMA_COURSE_ASSET_ROOT;
  return configured && path.isAbsolute(configured) ? configured : null;
}

export const GET: APIRoute = async (context) => {
  const { params, request } = context;
  const pathParam = params.path;
  let file: CourseFile | undefined;
  try {
    file = pathParam ? findCourseAsset(courseAssetUrl(pathParam)) : undefined;
  } catch {
    file = undefined;
  }
  if (!file) return courseAssetErrorResponse(404);

  let relativePath: string;
  try {
    relativePath = courseAssetSourcePath(file);
  } catch (error) {
    logOperationError(context, "course_assets.path_invariant.error", error);
    return courseAssetErrorResponse(500);
  }

  const configuredRoot = assetRoot();
  if (!configuredRoot) {
    logEvent(context, "error", "course_assets.root_unconfigured");
    return courseAssetErrorResponse(500);
  }
  const root = path.resolve(configuredRoot);
  const filePath = path.resolve(root, ...relativePath.split("/"));
  if (filePath !== root && !filePath.startsWith(`${root}${path.sep}`)) {
    logEvent(context, "error", "course_assets.path_escaped_root");
    return courseAssetErrorResponse(500);
  }

  let fileStats;
  try {
    fileStats = await stat(filePath);
  } catch {
    return courseAssetErrorResponse(500);
  }
  if (!fileStats.isFile() || fileStats.size !== file.sizeBytes)
    return courseAssetErrorResponse(500);

  const headers = courseAssetResponseHeaders(file.name, fileStats.size);
  if (request.method === "HEAD") return new Response(null, { headers });

  return new Response(Readable.toWeb(createReadStream(filePath)) as ReadableStream<Uint8Array>, {
    headers,
  });
};
