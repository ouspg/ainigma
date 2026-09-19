import { createReadStream } from "node:fs";
import { stat } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Readable } from "node:stream";
import type { APIRoute } from "astro";
import type { CourseFile } from "../../lib/learning/course-files";
import {
  courseAssetResponseHeaders,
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

function internalError(): Response {
  return new Response("Internal Server Error", {
    status: 500,
    headers: {
      "Content-Security-Policy": "default-src 'none'; sandbox",
      "Content-Type": "text/plain; charset=utf-8",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function notFound(): Response {
  return new Response("Not Found", {
    status: 404,
    headers: {
      "Content-Security-Policy": "default-src 'none'; sandbox",
      "Content-Type": "text/plain; charset=utf-8",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

export const GET: APIRoute = async ({ params, request }) => {
  const pathParam = params.path;
  let file: CourseFile | undefined;
  try {
    file = pathParam ? findCourseAsset(courseAssetUrl(pathParam)) : undefined;
  } catch {
    file = undefined;
  }
  if (!file) return notFound();

  let relativePath: string;
  try {
    relativePath = courseAssetSourcePath(file);
  } catch (error) {
    console.error("[ainigma course assets] generated path invariant failed", error);
    return internalError();
  }

  const root = path.resolve(assetRoot());
  const filePath = path.resolve(root, ...relativePath.split("/"));
  if (filePath !== root && !filePath.startsWith(`${root}${path.sep}`)) {
    console.error("[ainigma course assets] generated path escaped asset root");
    return internalError();
  }

  let fileStats;
  try {
    fileStats = await stat(filePath);
  } catch {
    return internalError();
  }
  if (!fileStats.isFile() || fileStats.size !== file.sizeBytes) return internalError();

  const headers = courseAssetResponseHeaders(file.name, fileStats.size);
  if (request.method === "HEAD") return new Response(null, { headers });

  return new Response(Readable.toWeb(createReadStream(filePath)) as ReadableStream<Uint8Array>, {
    headers,
  });
};
