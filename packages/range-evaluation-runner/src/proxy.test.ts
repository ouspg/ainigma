import { readFile, rm } from "node:fs/promises";
import { fakeProxy } from "./proxy-fixture.ts";
import { randomUUID } from "node:crypto";
import { describe, expect, it } from "vite-plus/test";
import { ingressTicketSchema, instanceSchema } from "./lifecycle.ts";
import { TargetProxy } from "./proxy.ts";
import { harnessActivitySchema, type HarnessActivityRecord } from "./trace.ts";

const ticket = ingressTicketSchema.parse("ain1_" + Buffer.alloc(32, 9).toString("base64url"));
const instance = instanceSchema.parse(randomUUID());

describe("runner proxy sidecar supervisor", () => {
  it("loads events from the sidecar, maps them to sanitized provider activity and shuts down", async () => {
    const fake = await fakeProxy(`
console.log(JSON.stringify({ event: "ready", version: 1, listen: "127.0.0.1:45678" }));
console.log(JSON.stringify({ event: "http_start", version: 1, attempt_id: "p1", route: "provider", method: "POST", host: "api.provider.test", mitm: true }));
console.log(JSON.stringify({ event: "http_end", version: 1, attempt_id: "p1", route: "provider", method: "POST", host: "api.provider.test", status: 200, outcome: "success", duration_ms: 4, request_bytes: 2, response_bytes: 3 }));
setInterval(() => {}, 10000);
`);
    const activity: HarnessActivityRecord[] = [];
    const two = Promise.withResolvers<void>();
    const proxy = await TargetProxy.start({
      instance,
      ticket,
      gatewayCa: Buffer.from("gateway-ca"),
      options: {
        binary: fake.path,
        providers: [{ host: "api.provider.test", port: 443, mitm: true }],
      },
      signal: new AbortController().signal,
      onActivity(record) {
        const parsed = harnessActivitySchema.parse(record);
        activity.push(parsed);
        if (activity.length === 2) two.resolve();
      },
    });
    try {
      expect(proxy.url.href).toBe("http://127.0.0.1:45678/");
      await two.promise;
      expect(activity).toMatchObject([
        {
          type: "http",
          phase: "start",
          attempt_id: "px-p1",
          method: "POST",
          destination_class: "provider",
        },
        {
          type: "http",
          phase: "end",
          attempt_id: "px-p1",
          method: "POST",
          destination_class: "provider",
          status: 200,
          outcome: "success",
          request_bytes: 2,
          response_bytes: 3,
        },
      ]);
      expect(JSON.stringify(activity)).not.toContain("api.provider.test");
      expect(JSON.stringify(activity)).not.toContain(ticket);
    } finally {
      await proxy.close();
      await rm(fake.dir, { recursive: true, force: true });
    }
  });

  it("publishes and refreshes the private target ticket file", async () => {
    const fake = await fakeProxy(`
console.log(JSON.stringify({ event: "ready", version: 1, listen: "127.0.0.1:45678" }));
setInterval(() => {}, 10000);
`);
    const proxy = await TargetProxy.start({
      instance,
      ticket,
      gatewayCa: Buffer.from("gateway-ca"),
      options: { binary: fake.path },
      signal: new AbortController().signal,
      onActivity() {},
    });
    try {
      const ticketPath = proxy.ticketPath;
      expect(await readFile(ticketPath, "utf8")).toBe(ticket);
      const refreshed = ingressTicketSchema.parse(
        "ain1_" + Buffer.alloc(32, 4).toString("base64url"),
      );
      await proxy.updateTicket(refreshed);
      expect(await readFile(ticketPath, "utf8")).toBe(refreshed);
      await expect(proxy.updateTicket("ain1_short")).rejects.toThrow();
      expect(await readFile(ticketPath, "utf8")).toBe(refreshed);
    } finally {
      await proxy.close();
      await rm(fake.dir, { recursive: true, force: true });
    }
  });

  it("rejects malformed or early-exiting sidecar output", async () => {
    const invalid = await fakeProxy(
      `console.log(JSON.stringify({ event: "http_start", version: 1, extra: "leak" }));`,
    );
    try {
      await expect(
        TargetProxy.start({
          instance,
          ticket,
          gatewayCa: Buffer.from("gateway-ca"),
          options: { binary: invalid.path },
          signal: new AbortController().signal,
          onActivity() {},
        }),
      ).rejects.toThrow("Invalid proxy event");
    } finally {
      await rm(invalid.dir, { recursive: true, force: true });
    }
  });
});
