import { jsonResponse } from "./endpoint";

export type JsonBodyResult = { readonly data: unknown } | { readonly response: Response };

/** Read a JSON request without allowing a chunked body to bypass the byte limit. */
export async function readBoundedJson(
  request: Request,
  maximumBytes: number,
): Promise<JsonBodyResult> {
  const declaredLength = request.headers.get("Content-Length");
  if (declaredLength !== null) {
    const parsedLength = Number(declaredLength);
    if (!/^\d+$/.test(declaredLength) || !Number.isSafeInteger(parsedLength)) {
      return { response: jsonResponse({ error: "invalid_content_length" }, 400) };
    }
    if (parsedLength > maximumBytes) {
      return { response: jsonResponse({ error: "request_too_large" }, 413) };
    }
  }

  if (!request.body) {
    return { response: jsonResponse({ error: "invalid_json_body" }, 400) };
  }

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let byteLength = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      byteLength += value.byteLength;
      if (byteLength > maximumBytes) {
        await reader.cancel();
        return { response: jsonResponse({ error: "request_too_large" }, 413) };
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const bytes = new Uint8Array(byteLength);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

  try {
    return { data: JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) };
  } catch {
    return { response: jsonResponse({ error: "invalid_json_body" }, 400) };
  }
}
