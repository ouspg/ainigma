import type { APIRoute } from "astro";
import { z } from "astro/zod";
import { resolveTaskDownload } from "../../../../../lib/task-workspace/repository";
import { taskKeySchema } from "../../../../../lib/learning/identifier-schemas";
import {
  jsonResponse,
  mapRpcError,
  requireEndpointRequest,
} from "../../../../../lib/http/endpoint";
import { loadTaskProgress } from "../../../../../lib/progress/task-progress";
import {
  getSupabasePublicConfig,
  getSupabaseServerConfig,
} from "../../../../../lib/supabase/config";

const outputIdSchema = z.uuid();
const SIGNED_DOWNLOAD_TTL_SECONDS = 60;

export const GET: APIRoute = async (context) => {
  const authorized = requireEndpointRequest(context, "courseTaskDownload");
  const { courseRouteKey } = authorized.params;

  const taskKey = taskKeySchema.safeParse(context.url.searchParams.get("taskKey"));
  const outputId = outputIdSchema.safeParse(context.params.output);
  if (!taskKey.success || !outputId.success) {
    return jsonResponse({ error: "invalid_task_download_request" }, 400);
  }

  try {
    const progress = await loadTaskProgress(authorized.supabase, courseRouteKey, taskKey.data);
    const download = await resolveTaskDownload(authorized.supabase, progress.taskId, outputId.data);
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

    return new Response(null, {
      status: 303,
      headers: { Location: signedUrl.href },
    });
  } catch (error) {
    return mapRpcError(error, context);
  }
};
