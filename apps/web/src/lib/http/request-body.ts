import { jsonResponse } from "./endpoint";

type BodyResult<Data> = { readonly data: Data } | { readonly response: Response };
class BodyTooLargeError extends Error {}

/** One byte limit and deadline for both declared and streamed request bodies. */
async function readBoundedBytes(
  request: Request,
  maximumBytes: number,
): Promise<BodyResult<Uint8Array<ArrayBuffer>>> {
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

  if (!request.body) return { data: new Uint8Array(0) };

  const chunks: Uint8Array[] = [];
  let byteLength = 0;
  const signal = AbortSignal.any([request.signal, AbortSignal.timeout(10_000)]);
  try {
    await request.body.pipeTo(
      new WritableStream<Uint8Array>({
        write(value) {
          byteLength += value.byteLength;
          if (byteLength > maximumBytes) throw new BodyTooLargeError();
          chunks.push(value);
        },
      }),
      { signal },
    );
  } catch (error) {
    if (error instanceof BodyTooLargeError)
      return { response: jsonResponse({ error: "request_too_large" }, 413) };
    return {
      response: jsonResponse(
        { error: signal.aborted ? "request_body_timeout" : "invalid_request_body" },
        signal.aborted ? 408 : 400,
      ),
    };
  }

  const bytes = new Uint8Array(byteLength);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return { data: bytes };
}

export async function readBoundedJson(
  request: Request,
  maximumBytes: number,
): Promise<BodyResult<unknown>> {
  const body = await readBoundedBytes(request, maximumBytes);
  if ("response" in body) return body;
  try {
    return { data: JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(body.data)) };
  } catch {
    return { response: jsonResponse({ error: "invalid_json_body" }, 400) };
  }
}

export async function readBoundedForm(request: Request): Promise<BodyResult<FormData>> {
  const body = await readBoundedBytes(request, 64 * 1024);
  if ("response" in body) return body;
  try {
    return { data: await new Response(body.data.buffer, { headers: request.headers }).formData() };
  } catch {
    return { response: jsonResponse({ error: "invalid_form_body" }, 400) };
  }
}
