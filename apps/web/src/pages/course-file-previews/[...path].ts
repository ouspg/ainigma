import type { APIRoute } from "astro";
import {
  courseFilePreviewResponseHeaders,
  courseAssetErrorResponse,
  findCourseFilePreview,
} from "../../lib/learning/course-assets";
import { courseFilePreviewUrl } from "../../lib/learning/course-asset-path";
import { logOperationError } from "../../lib/observability/log";

export const GET: APIRoute = async (context) => {
  const { params } = context;
  let loader: (() => Promise<string>) | undefined;
  try {
    loader = params.path ? findCourseFilePreview(courseFilePreviewUrl(params.path)) : undefined;
  } catch {
    loader = undefined;
  }
  if (!loader) return courseAssetErrorResponse(404);

  try {
    const previewHtml = await loader();
    const sizeBytes = new TextEncoder().encode(previewHtml).byteLength;
    return new Response(previewHtml, {
      headers: courseFilePreviewResponseHeaders(sizeBytes),
    });
  } catch (error) {
    logOperationError(context, "course_file_previews.load.error", error);
    return courseAssetErrorResponse(500);
  }
};
