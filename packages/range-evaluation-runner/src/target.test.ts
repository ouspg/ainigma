import { randomBytes, randomUUID } from "node:crypto";
import { EventEmitter } from "node:events";
import type { RequestOptions } from "node:https";
import { Readable } from "node:stream";
import { beforeEach, expect, it, vi } from "vite-plus/test";
import { executionPolicy } from "./execution-policy.ts";
import { ingressTicketSchema, instanceSchema } from "./lifecycle.ts";
import { targetHttp } from "./target.ts";

const request = vi.hoisted(() => vi.fn());
vi.mock("node:https", () => ({ request }));
vi.mock("node:fs", () => ({ readFileSync: () => Buffer.from("pinned CA") }));

const instance = instanceSchema.parse(randomUUID());
const ticket = ingressTicketSchema.parse("ain1_" + randomBytes(32).toString("base64url"));
const access = { instance, ticket, signal: new AbortController().signal };
const hostname = instance + ".targets.test";

function respond(status: number, body: Buffer, contentType = "application/json") {
  const end = vi.fn();
  request.mockImplementationOnce(
    (_options: RequestOptions, receive: (stream: Readable) => void) => {
      receive(
        Object.assign(Readable.from([body]), {
          statusCode: status,
          headers: { "content-type": contentType },
        }),
      );
      return Object.assign(new EventEmitter(), { end });
    },
  );
  return end;
}

beforeEach(() => {
  request.mockReset();
});

it("reuses the ticket only at the fixed gateway and records byte counts without content", async () => {
  const record = vi.fn();
  const http = targetHttp(access, record);
  const payload = { label: "é" };
  const encoded = JSON.stringify(payload);
  const sent = Buffer.byteLength(encoded);
  const read = respond(200, Buffer.from(encoded));
  const write = respond(201, Buffer.from("{}"));
  await expect(http.get("/input")).resolves.toEqual(payload);
  await expect(http.post("/review", payload)).resolves.toEqual({});
  expect(read).toHaveBeenCalledExactlyOnceWith("");
  expect(write).toHaveBeenCalledExactlyOnceWith(encoded);
  const options = {
    hostname,
    port: 55401,
    agent: false,
    ca: Buffer.from("pinned CA"),
    signal: expect.any(AbortSignal),
  };
  const headers = { "X-Ainigma-Ticket": ticket };
  expect(request.mock.calls[0]?.[0]).toMatchObject({ ...options, method: "GET", path: "/input" });
  expect(request.mock.calls[0]?.[0].headers).toStrictEqual(headers);
  expect(request.mock.calls[1]?.[0]).toMatchObject({ ...options, method: "POST", path: "/review" });
  expect(request.mock.calls[1]?.[0].headers).toStrictEqual({
    ...headers,
    Origin: "https://" + hostname + ":55401",
    "Content-Type": "application/json",
    "Content-Length": sent,
  });
  expect(record.mock.calls).toEqual([
    [{ method: "GET", status: 200, sent: 0, received: sent, duration_ms: expect.any(Number) }],
    [{ method: "POST", status: 201, sent, received: 2, duration_ms: expect.any(Number) }],
  ]);
});

it("rejects foreign destinations and oversized requests before opening a connection", async () => {
  const http = targetHttp(access, vi.fn());
  for (const path of [
    "https://other.invalid/",
    "//other.invalid/",
    "/bad\npath",
    "/\\other",
    "/#fragment",
  ]) {
    await expect(http.get(path)).rejects.toThrow("Invalid target request");
  }
  await expect(http.post("/review", "é".repeat(9000))).rejects.toThrow("Invalid target request");
  expect(request).not.toHaveBeenCalled();
});

it("stops single-decision requests at the shared policy limit before dispatch", async () => {
  const http = targetHttp(access, vi.fn());
  const limit = executionPolicy.single_decision_max_requests;
  for (let count = 0; count < limit; count++) {
    respond(200, Buffer.from("{}"));
    await http.get("/input");
  }
  await expect(http.get("/input")).rejects.toThrow(`request limit reached (${limit})`);
  expect(request).toHaveBeenCalledTimes(limit);
});

it("rejects redirects, invalid content and oversized responses without retrying", async () => {
  const http = targetHttp(access, vi.fn());
  respond(302, Buffer.from("{}"));
  respond(200, Buffer.from("{}"), "text/plain");
  respond(200, Buffer.from([0x22, 0xff, 0x22]));
  respond(200, Buffer.alloc(16385));
  for (let count = 0; count < 4; count++) await expect(http.get("/input")).rejects.toThrow();
  expect(request).toHaveBeenCalledTimes(4);
});
