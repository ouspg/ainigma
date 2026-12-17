import { describe, expect, it } from "vite-plus/test";
import { captureExchange, httpDetailsSchema } from "./http-capture.ts";
import { proxyEventSchema } from "./proxy.ts";
import { streamEventSchema } from "./trace.ts";

const url = "https://target.test/records?tag=a&tag=b";
const detail = {
  url,
  request_headers: [],
  response_headers: [],
  request_body: "",
  response_body: "ok",
  request_body_truncated: false,
  response_body_truncated: false,
};

describe("operator HTTP diagnostics", () => {
  it("only accepts separate HTTP stream events and inspectable sidecar routes", () => {
    const event = {
      schema_version: 1,
      sequence: 1,
      captured_at: new Date().toISOString(),
      session_id: "s1",
      kind: "http_exchange",
      http_exchange: { ...detail, attempt_id: "px-p1" },
    };
    expect(streamEventSchema.safeParse(event).success).toBe(true);
    for (const invalid of [
      { ...event, kind: "status" },
      { ...event, text: "not allowed" },
      { ...event, http_exchange: undefined },
    ])
      expect(streamEventSchema.safeParse(invalid).success).toBe(false);
    const end = {
      version: 1,
      event: "http_end",
      attempt_id: "p1",
      route: "target",
      method: "GET",
      outcome: "success",
      duration_ms: 3,
      http_details: detail,
    };
    for (const route of ["target", "external"])
      expect(proxyEventSchema.safeParse({ ...end, route }).success).toBe(true);
    for (const route of ["provider", "denied"])
      expect(proxyEventSchema.safeParse({ ...end, route }).success).toBe(false);
    for (const response_headers_ms of [0, 3, 4]) {
      expect(
        proxyEventSchema.safeParse({
          ...end,
          http_details: { ...detail, response_headers_ms },
        }).success,
      ).toBe(response_headers_ms <= end.duration_ms);
    }
  });

  it("keeps zero TCP connect time distinct from unknown and omits it on reused sockets", () => {
    const observed = {
      ...detail,
      request_http_version: "HTTP/2",
      response_http_version: "HTTP/1.1",
      upstream_connection_id: 1,
      upstream_tls_version: "TLS 1.3",
      response_headers_ms: 5,
    };
    const fresh = {
      ...observed,
      upstream_connection_reused: false,
      tcp_connect_ms: 0,
    };
    const reused = { ...observed, upstream_connection_reused: true };
    expect(httpDetailsSchema.parse(fresh)).toEqual(fresh);
    expect(httpDetailsSchema.parse(reused)).toEqual(reused);
    expect(httpDetailsSchema.parse({ ...fresh, dns_ms: 1, tls_handshake_ms: 4 })).toEqual(fresh);
    for (const invalid of [
      { ...fresh, tcp_connect_ms: 6 },
      { ...fresh, dns_ms: 1, tls_handshake_ms: 5 },
      { ...reused, tcp_connect_ms: 0 },
      { ...reused, dns_ms: 0 },
      { ...reused, tls_handshake_ms: 0 },
    ])
      expect(httpDetailsSchema.safeParse(invalid).success).toBe(false);
  });

  it("rejects unsafe sidecar output before any observer receives it", () => {
    for (const invalid of [
      { request_http_version: "HTTP/4" },
      { response_http_version: null },
      { upstream_tls_version: "TLSv1.3" },
      { upstream_connection_id: 0 },
      { upstream_connection_reused: "false" },
      { response_headers_ms: -1 },
      { tcp_connect_ms: 0.1 },
      { dns_ms: Number.MAX_SAFE_INTEGER + 1 },
      { tls_handshake_ms: null },
      { url: "https://username:secret@target.test/" },
      { url: "https://@target.test/" },
      { url: "https://target.test/?q=Bearer+credential" },
      { url: "https://target.test/?%74oken=value" },
      { url: "https://target.test/?access_key=value" },
      { request_headers: [{ name: "authorization", value: "private" }] },
      { request_headers: [{ name: "x-ainigma-ticket", value: "[redacted]" }] },
      { response_headers: [{ name: "set-cookie", value: "key=secret" }] },
      { request_body: "x".repeat(8193) },
      { request_body: "never\u0001display" },
      { response_body: "é".repeat(4097) },
      { response_body_unavailable: "binary" },
      { response_body: undefined, response_body_truncated: true },
      { response_body: '{"nested":[{"p\\u0061ssword":"danger"}]}' },
      { response_body: '{"hidden":"\\u0066lag{abcdef}"}' },
      { response_body: "access%5ftoken=hidden" },
      { response_body: "ain1_" + "A".repeat(43) },
    ]) {
      expect(httpDetailsSchema.safeParse({ ...detail, ...invalid }).success).toBe(false);
    }
  });

  it("keeps Unicode boundaries, detects reflected secrets and distinguishes omitted body states", () => {
    const long = Buffer.from("a".repeat(8191) + "é🙂");
    const result = captureExchange(
      "p1",
      url,
      [["authorization", "Bearer do-not-show"]],
      long,
      [["content-type", "application/json"]],
      Buffer.from('{"note":"do-not-show"}'),
    );
    expect(result).toMatchObject({
      request_body: "a".repeat(8191),
      request_body_truncated: true,
      response_body_unavailable: "filtered",
      response_body_truncated: false,
    });
    expect(JSON.stringify(result)).not.toContain("do-not-show");
    const unavailable = captureExchange(
      "p1",
      url,
      [["content-type", "image/png"]],
      Buffer.from([1, 2]),
      [["content-encoding", "gzip"]],
      Buffer.from("compressed"),
    );
    expect(unavailable).toMatchObject({
      request_body_unavailable: "binary",
      response_body_unavailable: "encoded",
    });
    const headers: [string, string][] = Array.from({ length: 34 }, (_, index) => [
      "x-extra-" + index,
      "private",
    ]);
    const bounded = captureExchange("p1", url, headers, Buffer.alloc(0), [], undefined);
    expect(bounded?.request_headers).toHaveLength(32);
    expect(bounded?.request_headers_truncated).toBe(true);
    expect(JSON.stringify(bounded)).not.toContain("private");
  });
});
