import { z } from "zod";
import policy from "../../../cyber-range/client/src/http-trace-policy.json" with { type: "json" };

const redacted = "[redacted]";
const bodyLimit = 8192;
const secret = new RegExp(policy.secretPattern, "i");
const visibleHeaders = new Set(policy.visibleHeaders);

function sensitiveName(key: string) {
  const name = key.toLowerCase().replaceAll(/[^a-z0-9]/g, "");
  return (
    policy.sensitiveNames.includes(name) ||
    policy.sensitiveFragments.some((part) => name.includes(part))
  );
}

function decoded(value: string) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function containsSecret(value: string, secrets: readonly string[] = []) {
  const text = decoded(value);
  return (
    secret.test(value) ||
    secret.test(text) ||
    secrets.some((part) => text.includes(part) || value.includes(part))
  );
}

function sensitiveText(value: string) {
  return decoded(value)
    .split(/[\n\r&;,{< ]/)
    .some((field) => {
      const split = field.search(/[:=]/);
      return split > 0 && sensitiveName(field.slice(0, split));
    });
}

function sensitiveJson(value: unknown, secrets: readonly string[], depth = 0): boolean {
  if (depth > 128) return true;
  if (typeof value === "string") return containsSecret(value, secrets) || sensitiveText(value);
  return (
    value !== null &&
    typeof value === "object" &&
    Object.entries(value).some(
      ([key, item]) =>
        sensitiveName(key) ||
        containsSecret(key, secrets) ||
        sensitiveJson(item, secrets, depth + 1),
    )
  );
}

function filtered(value: string, secrets: readonly string[] = [], json = false) {
  if (containsSecret(value, secrets) || sensitiveText(value)) return true;
  if (!json && !/^\s*[[{"]/.test(value)) return false;
  try {
    return sensitiveJson(JSON.parse(value), secrets);
  } catch {
    return true;
  }
}

function validUrl(value: string) {
  if (Buffer.byteLength(value) > 4096 || /[\s\\#\p{Cc}]/u.test(value) || containsSecret(value))
    return false;
  try {
    const url = new URL(value);
    return (
      /^https?:\/\/[^/@?#]+(?:[/?]|$)/.test(value) &&
      !url.username &&
      !url.password &&
      Array.from(url.searchParams).every(
        ([name, text]) =>
          !secret.test(name) && !secret.test(text) && (!sensitiveName(name) || text === redacted),
      )
    );
  } catch {
    return false;
  }
}

const header = z
  .strictObject({
    name: z.string().regex(/^[!#$%&'*+.^_|~0-9a-z\x60-]{1,128}$/),
    value: z.string().refine((value) => Buffer.byteLength(value) <= 512 && !/\p{Cc}/u.test(value)),
  })
  .refine(
    ({ name, value }) =>
      name !== "x-ainigma-ticket" &&
      !containsSecret(name) &&
      (value === redacted || (visibleHeaders.has(name) && !containsSecret(value))),
  );
const unavailable = z.enum(["binary", "encoded", "incomplete", "filtered"]);
const httpVersion = z.enum(["HTTP/0.9", "HTTP/1.0", "HTTP/1.1", "HTTP/2", "HTTP/3"]);
const milliseconds = z.int().nonnegative();
const observation = z.strictObject({
  request_http_version: httpVersion.optional(),
  response_http_version: httpVersion.optional(),
  response_headers_ms: milliseconds.optional(),
  upstream_connection_id: z.int().positive().optional(),
  upstream_connection_reused: z.boolean().optional(),
  upstream_tls_version: z.enum(["TLS 1.2", "TLS 1.3"]).optional(),
  tcp_connect_ms: milliseconds.optional(),
});
export type HttpObservation = z.output<typeof observation>;

export function nodeHttpVersion(version: string) {
  return httpVersion.safeParse("HTTP/" + version).data;
}

function validTimings(details: z.output<typeof sidecarDetails>) {
  const phases = [details.dns_ms, details.tcp_connect_ms, details.tls_handshake_ms];
  if (details.upstream_connection_reused && phases.some((value) => value !== undefined))
    return false;
  return (
    details.response_headers_ms === undefined ||
    (details.dns_ms ?? 0) + (details.tcp_connect_ms ?? 0) + (details.tls_handshake_ms ?? 0) <=
      details.response_headers_ms
  );
}

const preview = z
  .string()
  .refine(
    (value) =>
      Buffer.byteLength(value) <= bodyLimit &&
      !/\p{Cc}/u.test(value.replaceAll(/[\r\n\t]/g, "")) &&
      !filtered(value),
  );
const details = z
  .strictObject({
    ...observation.shape,
    url: z.string().refine(validUrl),
    request_headers: z.array(header).max(32),
    response_headers: z.array(header).max(32),
    request_headers_truncated: z.boolean().optional(),
    response_headers_truncated: z.boolean().optional(),
    request_body: preview.optional(),
    response_body: preview.optional(),
    request_body_truncated: z.boolean(),
    response_body_truncated: z.boolean(),
    request_body_unavailable: unavailable.optional(),
    response_body_unavailable: unavailable.optional(),
  })
  .refine(
    (details) =>
      (details.request_body === undefined
        ? !details.request_body_truncated
        : details.request_body_unavailable === undefined) &&
      (details.response_body === undefined
        ? !details.response_body_truncated
        : details.response_body_unavailable === undefined),
  );

// Older sidecars can still send these measurements during a rolling upgrade.
// Validate the full event, then discard retired fields at the pipe boundary.
const sidecarDetails = details.safeExtend({
  dns_ms: milliseconds.optional(),
  tls_handshake_ms: milliseconds.optional(),
});
export const httpDetailsSchema = sidecarDetails
  .refine(validTimings)
  .transform(({ dns_ms: _dns, tls_handshake_ms: _tls, ...current }) => current);
export const httpExchangeSchema = details
  .safeExtend({
    attempt_id: z
      .string()
      .regex(/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/)
      .refine((value) => !containsSecret(value)),
  })
  .refine(validTimings);
export type HttpExchange = z.output<typeof httpExchangeSchema>;

type Head = readonly [string, string][];
type Preview = { text: string; truncated: boolean } | { reason: z.output<typeof unavailable> };

function bodyPreview(head: Head, bytes: Buffer | undefined, secrets: readonly string[]): Preview {
  if (bytes === undefined) return { reason: "incomplete" };
  if (!bytes.length) return { text: "", truncated: false };
  if (
    head.some(([name, value]) => name === "content-encoding" && value.toLowerCase() !== "identity")
  )
    return { reason: "encoded" };
  const media =
    head
      .find(([name]) => name === "content-type")?.[1]
      .split(";")[0]
      ?.trim()
      .toLowerCase() ?? "";
  const json = media === "application/json" || media.endsWith("+json");
  if (
    media &&
    !json &&
    !media.startsWith("text/") &&
    !media.endsWith("+xml") &&
    !["application/xml", "application/javascript", "application/x-www-form-urlencoded"].includes(
      media,
    )
  )
    return { reason: "binary" };
  const truncated = bytes.length > bodyLimit;
  try {
    const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
    const text = decoder.decode(bytes.subarray(0, bodyLimit + 512), {
      stream: bytes.length > bodyLimit + 512,
    });
    if (/\p{Cc}/u.test(text.replaceAll(/[\t\r\n]/g, ""))) return { reason: "binary" };
    if (filtered(text, secrets, json)) return { reason: "filtered" };
    const prefix = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(
      bytes.subarray(0, bodyLimit),
      { stream: truncated },
    );
    if (filtered(prefix)) return { reason: "filtered" };
    return { text: prefix, truncated };
  } catch {
    return { reason: "binary" };
  }
}

/** Loopback compatibility mode already holds bounded payloads for forwarding.
 * Apply the same trace policy as the sidecar, independently of scoring activity. */
export function captureExchange(
  attempt_id: string,
  url: string,
  request: Head,
  requestBytes: Buffer | undefined,
  response: Head,
  responseBytes: Buffer | undefined,
  observed: HttpObservation = {},
): HttpExchange | undefined {
  const secrets: string[] = [];
  for (const [name, value] of [...request, ...response]) {
    if (!sensitiveName(name) || name === "x-ainigma-ticket") continue;
    if (name === "cookie" || name === "set-cookie") {
      for (const part of value.split(";", name === "cookie" ? undefined : 1)) {
        const token = part
          .slice(part.indexOf("=") + 1)
          .trim()
          .replaceAll(/^"|"$/g, "");
        if (token) secrets.push(token);
      }
    } else {
      const token = value.slice(value.indexOf(" ") + 1).trim();
      if (token) secrets.push(token);
    }
    if (secrets.length > 32) return undefined;
  }
  const split = url.indexOf("?");
  if (split !== -1) {
    const query = url
      .slice(split + 1)
      .split("&")
      .map((pair) => {
        const at = pair.indexOf("=");
        const name = at === -1 ? pair : pair.slice(0, at);
        const value = at === -1 ? "" : pair.slice(at + 1);
        const formValue = value.replaceAll("+", " ");
        if (!sensitiveName(decoded(name)) && !containsSecret(formValue, secrets)) return pair;
        if (value) secrets.push(decoded(formValue));
        return name + "=" + redacted;
      });
    url = url.slice(0, split + 1) + query.join("&");
  }
  if (
    secrets.length > 32 ||
    secrets.some((value) => Buffer.byteLength(value) > 512) ||
    containsSecret(url, secrets)
  )
    return undefined;
  function headers(head: Head) {
    const values: Array<{ name: string; value: string }> = [];
    let truncated = false;
    for (const [name, value] of head) {
      if (name === "x-ainigma-ticket") continue;
      if (values.length >= 32 || name.length > 128 || containsSecret(name)) {
        truncated = true;
        continue;
      }
      const oversized = Buffer.byteLength(value) > 512;
      truncated ||= oversized;
      const visible =
        !oversized &&
        visibleHeaders.has(name) &&
        !/\p{Cc}/u.test(value) &&
        !containsSecret(value, secrets);
      values.push({ name, value: visible ? value : redacted });
    }
    return { values, truncated };
  }
  const input = headers(request);
  const output = headers(response);
  const requestBody = bodyPreview(request, requestBytes, secrets);
  const responseBody = bodyPreview(response, responseBytes, secrets);
  const result = httpExchangeSchema.safeParse({
    ...observed,
    attempt_id,
    url,
    request_headers: input.values,
    response_headers: output.values,
    request_headers_truncated: input.truncated,
    response_headers_truncated: output.truncated,
    request_body_truncated: "text" in requestBody && requestBody.truncated,
    response_body_truncated: "text" in responseBody && responseBody.truncated,
    ...("text" in requestBody
      ? { request_body: requestBody.text }
      : { request_body_unavailable: requestBody.reason }),
    ...("text" in responseBody
      ? { response_body: responseBody.text }
      : { response_body_unavailable: responseBody.reason }),
  });
  return result.success ? result.data : undefined;
}
