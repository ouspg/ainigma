import { createClient } from "@supabase/supabase-js";

// This function deliberately has a small job. Edge Functions have short
// request lifetimes and a webhook body is an untrusted, replayable hint. The
// function authenticates GitHub's delivery and commits it to the durable
// inbox; the Rust worker then fetches authoritative GitHub state and owns all
// reconciliation, provider throttling, leases, and retries. Returning 202 only
// after the inbox commit lets GitHub retry a transient database failure without
// making the Edge runtime responsible for course-access mutations.
const MAX_BODY_BYTES = 1_048_576;
const PROVIDER_KIND = "github";
const encoder = new TextEncoder();

function jsonResponse(body: Record<string, unknown>, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function hasSafeHeaderValue(
  value: string | null,
  maxLength: number,
): value is string {
  if (value === null || value.length === 0 || value.length > maxLength) {
    return false;
  }
  for (const character of value) {
    const codePoint = character.codePointAt(0) ?? 0;
    if (codePoint <= 0x1f || codePoint === 0x7f || /\s/u.test(character)) {
      return false;
    }
  }
  return true;
}

function decodeHex(value: string): ArrayBuffer {
  const decoded = new Uint8Array(new ArrayBuffer(value.length / 2));
  for (let index = 0; index < decoded.length; index += 1) {
    decoded[index] = Number.parseInt(value.slice(index * 2, index * 2 + 2), 16);
  }
  return decoded.buffer;
}

async function verifyGithubSignature(
  body: ArrayBuffer,
  signatureHeader: string | null,
  secret: string,
): Promise<boolean> {
  if (
    signatureHeader === null || !/^sha256=[0-9a-f]{64}$/.test(signatureHeader)
  ) {
    return false;
  }

  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );
  return crypto.subtle.verify(
    { name: "HMAC" },
    key,
    decodeHex(signatureHeader.slice("sha256=".length)),
    body,
  );
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return jsonResponse({ error: "method_not_allowed" }, 405);
  }

  const secret = Deno.env.get("GITHUB_WEBHOOK_SECRET");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!secret || !supabaseUrl || !serviceRoleKey) {
    // Do not reveal which deployment secret is missing to the caller.
    console.error("github webhook is missing its server-side configuration");
    return jsonResponse({ error: "webhook_unavailable" }, 500);
  }

  const contentLength = request.headers.get("content-length");
  if (contentLength !== null && Number(contentLength) > MAX_BODY_BYTES) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }

  const body = await request.arrayBuffer();
  if (body.byteLength === 0 || body.byteLength > MAX_BODY_BYTES) {
    return jsonResponse({ error: "payload_too_large" }, 413);
  }

  if (
    !(await verifyGithubSignature(
      body,
      request.headers.get("x-hub-signature-256"),
      secret,
    ))
  ) {
    return jsonResponse({ error: "invalid_signature" }, 401);
  }

  const deliveryId = request.headers.get("x-github-delivery");
  const eventName = request.headers.get("x-github-event");
  if (
    !hasSafeHeaderValue(deliveryId, 255) ||
    !hasSafeHeaderValue(eventName, 100) ||
    !/^[A-Za-z0-9_.-]+$/.test(eventName)
  ) {
    return jsonResponse({ error: "invalid_webhook_headers" }, 400);
  }

  let payload: unknown;
  try {
    payload = JSON.parse(
      new TextDecoder("utf-8", { fatal: true }).decode(body),
    );
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }
  if (
    payload === null || typeof payload !== "object" || Array.isArray(payload)
  ) {
    return jsonResponse({ error: "invalid_payload" }, 400);
  }

  const payloadAction = (payload as { action?: unknown }).action;
  const action = typeof payloadAction === "string" &&
      payloadAction.length > 0 &&
      payloadAction.length <= 100 &&
      payloadAction === payloadAction.trim()
    ? payloadAction
    : null;
  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
      detectSessionInUrl: false,
    },
  });
  const { data, error } = await supabase.rpc(
    "receive_external_platform_webhook",
    {
      p_provider_kind: PROVIDER_KIND,
      p_delivery_id: deliveryId,
      p_event_name: eventName,
      p_action: action,
      p_payload: payload,
    },
  );

  if (error) {
    console.error("github webhook inbox write failed", { code: error.code });
    const invalidInput = error.code === "22023" || error.code === "23514";
    return jsonResponse(
      {
        error: invalidInput ? "invalid_webhook" : "webhook_unavailable",
      },
      invalidInput ? 400 : 500,
    );
  }

  // A duplicate delivery is already durable, so it is safe to acknowledge it.
  return jsonResponse({ accepted: true, duplicate: data === false }, 202);
});
