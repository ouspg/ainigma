import { readFileSync } from "node:fs";
import { request } from "node:https";
import { executionPolicy } from "./execution-policy.ts";
import { instanceSchema, ingressTicketSchema, type Target } from "./lifecycle.ts";
import { maxTargetRequests, type Activity } from "./protocol.ts";

const maxBytes = 16 * 1024;
export interface TargetHttp {
  get(path: string): Promise<unknown>;
  post(path: string, value: unknown): Promise<unknown>;
}

// Fixed local test gateway. Never follow redirects or pass range keys to a target.
export function targetHttp(access: Target, record: (event: Activity) => void): TargetHttp {
  const instance = instanceSchema.parse(access.instance);
  const ticket = ingressTicketSchema.parse(access.ticket);
  const hostname = instance + ".targets.test";
  const ca = readFileSync("/certificate.pem");
  let requests = 0;
  async function exchange(method: "GET" | "POST", path: string, body: string): Promise<unknown> {
    const sent = Buffer.byteLength(body);
    if (++requests > maxTargetRequests)
      throw new Error(`Single-decision target request limit reached (${maxTargetRequests})`);
    if (
      sent > maxBytes ||
      path.length > 2048 ||
      !/^\/(?!\/)[\x21-\x7e]*$/.test(path) ||
      path.includes("\\") ||
      path.includes("#")
    )
      throw new Error("Invalid target request");
    const started = performance.now();
    const response = await new Promise<import("node:http").IncomingMessage>((resolve, reject) => {
      const req = request(
        {
          hostname,
          port: 55401,
          method,
          path,
          family: 4,
          lookup: (_host, _opts, done) => done(null, "127.0.0.1", 4),
          ca,
          agent: false,
          signal: AbortSignal.any([
            access.signal,
            AbortSignal.timeout(executionPolicy.single_decision_http_seconds * 1_000),
          ]),
          headers: {
            "X-Ainigma-Ticket": ticket,
            ...(method === "POST"
              ? {
                  "Content-Type": "application/json",
                  "Content-Length": sent,
                  Origin: "https://" + hostname + ":55401",
                }
              : {}),
          },
        },
        resolve,
      );
      req.once("error", reject);
      req.end(body);
    });
    let received = 0;
    const parts: Buffer[] = [];
    for await (const part of response) {
      if (!Buffer.isBuffer(part) || (received += part.length) > maxBytes)
        throw new Error("Invalid target response");
      parts.push(part);
    }
    record({
      method,
      status: response.statusCode ?? 0,
      sent,
      received,
      duration_ms: Math.round(performance.now() - started),
    });
    if (
      !response.statusCode ||
      response.statusCode < 200 ||
      response.statusCode >= 300 ||
      response.headers["content-type"]?.split(";")[0] !== "application/json"
    ) {
      throw new Error("Target rejected request");
    }
    return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(parts)));
  }
  return {
    get: (path) => exchange("GET", path, ""),
    post: (path, value) => exchange("POST", path, JSON.stringify(value)),
  };
}
