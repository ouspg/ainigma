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

export const prerender = false;

const developmentAssetRoot = fileURLToPath(new URL("../../../../../courses/", import.meta.url));

function assetRoot(): string {
  if (import.meta.env.DEV) return developmentAssetRoot;
  return process.env.AINIGMA_COURSE_ASSET_ROOT ?? path.resolve(process.cwd(), "../../courses");
}

export const GET: APIRoute = async ({ params, request }) => {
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
    console.error("[ainigma course assets] generated path invariant failed", error);
    return courseAssetErrorResponse(500);
  }

  const root = path.resolve(assetRoot());
  const filePath = path.resolve(root, ...relativePath.split("/"));
  if (filePath !== root && !filePath.startsWith(`${root}${path.sep}`)) {
    console.error("[ainigma course assets] generated path escaped asset root");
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
