import { randomUUID } from "node:crypto";
import { createServer } from "node:http";
import { describe, expect, it } from "vite-plus/test";
import { TargetForwarder } from "./forwarder.ts";
import type { HttpExchange } from "./http-capture.ts";
import { ingressTicketSchema, instanceSchema } from "./lifecycle.ts";
import { harnessActivitySchema, type HarnessActivityRecord } from "./trace.ts";

const ticket = ingressTicketSchema.parse("ain1_" + Buffer.alloc(32, 7).toString("base64url"));
const instance = instanceSchema.parse(randomUUID());

async function listen(server: ReturnType<typeof createServer>) {
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("No test address");
  return address.port;
}

describe("runner-owned target forwarder", () => {
  it("observes each target HTTP attempt, injects the ticket and counts body bytes", async () => {
    const seen: Array<{ ticket?: string | undefined; body: string }> = [];
    const server = createServer((request, response) => {
      let body = "";
      request.setEncoding("utf8");
      request.on("data", (chunk: string) => (body += chunk));
      request.on("end", () => {
        seen.push({ ticket: request.headers["x-ainigma-ticket"] as string | undefined, body });
        if (request.url === "/fail") {
          response.writeHead(503, { "content-type": "text/plain" }).end("down");
        } else {
          response.writeHead(201, { "content-type": "application/json" }).end('{"ok":true}');
        }
      });
    });
    const port = await listen(server);
    const activity: HarnessActivityRecord[] = [];
    const exchanges: HttpExchange[] = [];
    const forwarder = new TargetForwarder(
      { instance, ticket, signal: new AbortController().signal },
      {
        upstream: { protocol: "http", hostname: "127.0.0.1", port },
        onActivity: (record) => activity.push(harnessActivitySchema.parse(record)),
        onExchange: (exchange) => exchanges.push(exchange),
      },
    );
    try {
      const origin = await forwarder.start();
      const ok = await fetch(new URL("hello?x=1&x=two%20words&%74oken=hidden-param", origin), {
        method: "POST",
        body: "abc",
        headers: {
          "x-ainigma-ticket": "must-be-stripped",
          authorization: "Bearer hidden-value",
          cookie: "sid=hidden-cookie",
        },
      });
      expect(ok.status).toBe(201);
      expect(await ok.text()).toBe('{"ok":true}');
      expect(seen[0]).toEqual({ ticket, body: "abc" });

      const failed = await fetch(new URL("fail", origin));
      expect(failed.status).toBe(503);
      expect(await failed.text()).toBe("down");

      expect(activity.map((record) => `${record.phase}:${record.type}`)).toEqual([
        "start:http",
        "end:http",
        "start:http",
        "end:http",
      ]);
      expect(activity[0]).toMatchObject({
        phase: "start",
        method: "POST",
        destination_class: "target",
      });
      expect(activity[1]).toMatchObject({
        phase: "end",
        method: "POST",
        destination_class: "target",
        status: 201,
        outcome: "success",
        request_bytes: 3,
        response_bytes: 11,
      });
      expect(activity[3]).toMatchObject({
        phase: "end",
        method: "GET",
        destination_class: "target",
        status: 503,
        outcome: "http_error",
        request_bytes: 0,
        response_bytes: 4,
      });
      expect(typeof activity[1]?.duration_ms).toBe("number");
      expect(exchanges).toHaveLength(2);
      expect(exchanges[0]).toMatchObject({
        attempt_id: activity[1]?.attempt_id,
        request_http_version: "HTTP/1.1",
        response_http_version: "HTTP/1.1",
        upstream_connection_id: 1,
        upstream_connection_reused: false,
        request_body: "abc",
        response_body: '{"ok":true}',
        request_body_truncated: false,
        response_body_truncated: false,
      });
      expect(exchanges[0]?.url).toBe(
        "https://" + instance + ".targets.test:55401/hello?x=1&x=two%20words&%74oken=[redacted]",
      );
      expect(exchanges[1]?.response_body).toBe("down");
      expect(exchanges[1]?.upstream_connection_id).toBe(2);
      for (const [index, exchange] of exchanges.entries()) {
        expect(exchange.response_headers_ms).toBeGreaterThanOrEqual(0);
        expect(exchange.response_headers_ms).toBeLessThanOrEqual(
          activity[2 * index + 1]!.duration_ms!,
        );
        expect(exchange).not.toHaveProperty("upstream_tls_version");
        expect(exchange).not.toHaveProperty("tls_handshake_ms");
      }
      expect(JSON.stringify(exchanges)).not.toMatch(
        /hidden-|must-be-stripped|ain1_|x-ainigma-ticket/,
      );
      expect(JSON.stringify(activity)).not.toContain("hello");
    } finally {
      await forwarder.close();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });

  it("records a transport failure before a response is received", async () => {
    const probe = createServer();
    const port = await listen(probe);
    await new Promise<void>((resolve) => probe.close(() => resolve()));
    const activity: HarnessActivityRecord[] = [];
    const exchanges: HttpExchange[] = [];
    const forwarder = new TargetForwarder(
      { instance, ticket, signal: new AbortController().signal },
      {
        upstream: { protocol: "http", hostname: "127.0.0.1", port },
        onActivity: (record) => activity.push(harnessActivitySchema.parse(record)),
        onExchange: (exchange) => exchanges.push(exchange),
      },
    );
    try {
      const origin = await forwarder.start();
      const response = await fetch(new URL("unavailable", origin));
      expect(response.status).toBe(502);
      expect(activity).toHaveLength(2);
      expect(activity[1]).toMatchObject({
        phase: "end",
        destination_class: "target",
        outcome: "transport_failure",
        request_bytes: 0,
      });
      expect(activity[1]).not.toHaveProperty("status");
      expect(activity[1]).not.toHaveProperty("response_bytes");
      expect(exchanges[0]).toMatchObject({
        attempt_id: activity[1]?.attempt_id,
        request_http_version: "HTTP/1.1",
        request_body: "",
        response_body_unavailable: "incomplete",
      });
      expect(exchanges[0]).not.toHaveProperty("response_http_version");
      expect(exchanges[0]).not.toHaveProperty("response_headers_ms");
    } finally {
      await forwarder.close();
    }
  });
});
