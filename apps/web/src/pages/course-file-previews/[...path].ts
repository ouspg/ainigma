import type { APIRoute } from "astro";
import {
  courseFilePreviewResponseHeaders,
  findCourseFilePreview,
} from "../../lib/learning/course-assets";
import { courseFilePreviewUrl } from "../../lib/learning/course-asset-path";

export const prerender = false;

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

export const GET: APIRoute = async ({ params }) => {
  let loader: (() => Promise<string>) | undefined;
  try {
    loader = params.path ? findCourseFilePreview(courseFilePreviewUrl(params.path)) : undefined;
  } catch {
    loader = undefined;
  }
  if (!loader) return notFound();

  try {
    const previewHtml = await loader();
    const sizeBytes = new TextEncoder().encode(previewHtml).byteLength;
    return new Response(previewHtml, {
      headers: courseFilePreviewResponseHeaders(sizeBytes),
    });
  } catch (error) {
    console.error("[ainigma course file previews] generated preview failed", error);
    return internalError();
  }
};
