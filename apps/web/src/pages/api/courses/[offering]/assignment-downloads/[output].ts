import type { APIRoute } from "astro";
import { z } from "astro/zod";
import { resolveAssignmentDownload } from "../../../../../lib/assignment-workspace/repository";
import { assignmentKeySchema } from "../../../../../lib/challenges/submission";
import {
  jsonResponse,
  mapAssignmentError,
  parseCourseRouteParam,
  requireCourseMembership,
} from "../../../../../lib/http/endpoint";
import { markPrivateNoStore } from "../../../../../lib/http/response-cache";
import { loadAssignmentProgress } from "../../../../../lib/progress/assignment-progress";
import {
  getSupabasePublicConfig,
  getSupabaseServerConfig,
} from "../../../../../lib/supabase/config";

export const prerender = false;

const outputIdSchema = z.uuid();
const SIGNED_DOWNLOAD_TTL_SECONDS = 60;

export const GET: APIRoute = async (context) => {
  const courseRouteKey = parseCourseRouteParam(context.params);
  if (!courseRouteKey) return jsonResponse({ error: "course_not_found" }, 404);
  const authorized = await requireCourseMembership(context, courseRouteKey);
  if (authorized instanceof Response) return authorized;

  const assignmentKey = assignmentKeySchema.safeParse(
    new URL(context.request.url).searchParams.get("assignmentKey"),
  );
  const outputId = outputIdSchema.safeParse(context.params.output);
  if (!assignmentKey.success || !outputId.success) {
    return jsonResponse({ error: "invalid_assignment_download_request" }, 400);
  }

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      courseRouteKey,
      assignmentKey.data,
    );
    const download = await resolveAssignmentDownload(
      authorized.supabase,
      progress.assignmentId,
      outputId.data,
    );
    const { data, error } = await authorized.supabase.storage
      .from("assignment-downloads")
      .createSignedUrl(download.objectRef, SIGNED_DOWNLOAD_TTL_SECONDS, {
        download: download.downloadName,
      });
    if (error || !data.signedUrl) {
      throw new Error("Supabase Storage did not create an assignment download URL.", {
        cause: error,
      });
    }
    const signedUrl = new URL(data.signedUrl);
    if (signedUrl.origin !== new URL(getSupabaseServerConfig().url).origin) {
      throw new Error("Supabase Storage returned a download URL from an unexpected origin.");
    }
    const publicUrl = new URL(getSupabasePublicConfig().url);
    signedUrl.protocol = publicUrl.protocol;
    signedUrl.hostname = publicUrl.hostname;
    signedUrl.port = publicUrl.port;

    return markPrivateNoStore(
      new Response(null, {
        status: 303,
        headers: { Location: signedUrl.href },
      }),
    );
  } catch (error) {
    return mapAssignmentError(error);
  }
};
