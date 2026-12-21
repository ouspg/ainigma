import { readFileSync } from "node:fs";
import {
  createServer,
  request as httpRequest,
  type IncomingHttpHeaders,
  type IncomingMessage,
  type ServerResponse,
} from "node:http";
import { request as httpsRequest } from "node:https";
import { performance } from "node:perf_hooks";
import { TLSSocket } from "node:tls";
import { executionPolicy } from "./execution-policy.ts";
import {
  captureExchange,
  nodeHttpVersion,
  type HttpExchange,
  type HttpObservation,
} from "./http-capture.ts";
import { instanceSchema, ingressTicketSchema, type Target } from "./lifecycle.ts";
import type { HarnessActivityRecord, TraceOutcome } from "./trace.ts";

const maxRequestBytes = 1024 * 1024;
const maxResponseBytes = 4 * 1024 * 1024;
const allowedMethods = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"] as const;
type ForwardMethod = (typeof allowedMethods)[number];
const hopByHop = new Set([
  "connection",
  "keep-alive",
  "proxy-authenticate",
  "proxy-authorization",
  "te",
  "trailers",
  "transfer-encoding",
  "upgrade",
  "host",
  "content-length",
]);

function isAllowedMethod(value: string): value is ForwardMethod {
  return (allowedMethods as readonly string[]).includes(value);
}

function targetPath(value: string | undefined) {
  if (!value || value.length > 2048 || !value.startsWith("/") || value.includes("\\"))
    throw new Error("Invalid target path");
  for (let index = 0; index < value.length; index++) {
    const code = value.charCodeAt(index);
    if (!(code === 0x3f || (code >= 0x20 && code <= 0x7e && code !== 0x23)))
      throw new Error("Invalid target path");
  }
  if (value.startsWith("//")) throw new Error("Invalid target path");
  return value;
}

function requestBody(request: IncomingMessage) {
  return new Promise<Buffer>((resolve, reject) => {
    const chunks: Buffer[] = [];
    let bytes = 0;
    request.on("data", (chunk: unknown) => {
      if (!Buffer.isBuffer(chunk)) return reject(new Error("Invalid request body"));
      bytes += chunk.length;
      if (bytes > maxRequestBytes) {
        reject(new Error("Oversized request body"));
        request.destroy();
        return;
      }
      chunks.push(chunk);
    });
    request.once("end", () => resolve(Buffer.concat(chunks)));
    request.once("error", reject);
    request.once("aborted", () => reject(new Error("Request aborted")));
  });
}

function copyRequestHeaders(source: IncomingHttpHeaders, ticket: string) {
  const headers: Record<string, string> = {};
  for (const [name, value] of Object.entries(source)) {
    const lower = name.toLowerCase();
    if (hopByHop.has(lower) || lower === "x-ainigma-ticket") continue;
    if (typeof value === "string") headers[lower] = value;
    else if (Array.isArray(value)) headers[lower] = value.join(", ");
  }
  headers["x-ainigma-ticket"] = ticket;
  return headers;
}

export interface TargetForwarderOptions {
  readonly ca?: Buffer;
  readonly ticket?: string;
  /** Internal target override used by tests; production uses the assigned HTTPS origin. */
  readonly upstream?: {
    readonly protocol: "http" | "https";
    readonly hostname: string;
    readonly port: number;
    readonly ca?: Buffer;
  };
  /**
   * Runner-owned HTTP observations. The forwarder emits one start and one end
   * per dispatched request, including upstream failures, redirects and retries.
   */
  readonly onActivity?: (record: HarnessActivityRecord) => void;
  readonly onExchange?: (exchange: HttpExchange) => void;
  readonly onFailure?: (error: unknown) => void;
}

/**
 * Runner-owned loopback forwarder/proxy for all harnesses. The harness gets
 * only this local origin; the runner injects the ingress ticket, enforces the
 * run's scope and lifetime, and observes each target HTTP attempt.
 */
export class TargetForwarder {
  private readonly access: Target;
  private readonly instance;
  private readonly server;
  private readonly ca: Buffer | undefined;
  private readonly upstream: {
    readonly protocol: "http" | "https";
    readonly hostname: string;
    readonly port: number;
    readonly ca?: Buffer;
  };
  private readonly targetOrigin: string;
  private readonly onActivity: ((record: HarnessActivityRecord) => void) | undefined;
  private readonly onExchange: TargetForwarderOptions["onExchange"];
  private readonly onFailure: TargetForwarderOptions["onFailure"];
  private ticket: string;
  private localOrigin: string | undefined;
  private closed = false;
  private attempts = 0;
  private connections = 0;

  constructor(access: Target, options: TargetForwarderOptions = {}) {
    this.access = access;
    this.instance = instanceSchema.parse(access.instance);
    this.targetOrigin = `https://${this.instance}.targets.test:55401`;
    this.ticket = ingressTicketSchema.parse(options.ticket ?? access.ticket);
    this.upstream = options.upstream ?? {
      protocol: "https",
      hostname: `${this.instance}.targets.test`,
      port: 55401,
    };
    this.ca =
      this.upstream.ca ??
      options.ca ??
      (this.upstream.protocol === "https" ? readFileSync("/certificate.pem") : undefined);
    this.onActivity = options.onActivity;
    this.onExchange = options.onExchange;
    this.onFailure = options.onFailure;
    this.server = createServer((request, response) => {
      void this.handle(request, response).catch(() => {
        if (!response.headersSent) response.writeHead(502).end();
        else response.destroy();
      });
    });
  }

  setTicket(ticket: string) {
    this.ticket = ingressTicketSchema.parse(ticket);
  }

  async start(): Promise<URL> {
    if (this.localOrigin) return new URL(this.localOrigin);
    await new Promise<void>((resolve, reject) => {
      this.server.once("error", reject);
      this.server.listen(0, "127.0.0.1", () => {
        this.server.off("error", reject);
        resolve();
      });
    });
    const address = this.server.address();
    if (!address || typeof address === "string") throw new Error("Forwarder did not bind");
    this.localOrigin = `http://127.0.0.1:${address.port}/`;
    return new URL(this.localOrigin);
  }

  async close() {
    if (this.closed) return;
    this.closed = true;
    await new Promise<void>((resolve) => this.server.close(() => resolve()));
  }

  private observe(record: HarnessActivityRecord) {
    try {
      this.onActivity?.(record);
    } catch (error) {
      // Report collection failures independently of the proxied HTTP result.
      this.onFailure?.(error);
    }
  }

  private upstreamOutcome(error: unknown): TraceOutcome {
    if (this.access.signal.aborted) return "cancelled";
    if (error instanceof Error) {
      if (error.message === "Oversized upstream body") return "error";
      const cause = (error as { cause?: unknown }).cause;
      const causeName = cause instanceof Error ? cause.name : "";
      if (
        error.name === "TimeoutError" ||
        error.name === "AbortError" ||
        causeName === "TimeoutError"
      )
        return "timeout";
    }
    return "transport_failure";
  }

  private async handle(request: IncomingMessage, response: ServerResponse) {
    if (this.closed || this.access.signal.aborted) {
      response.writeHead(503).end();
      return;
    }
    const method = request.method?.toUpperCase() ?? "";
    if (!isAllowedMethod(method) || !this.localOrigin) {
      response.writeHead(405).end();
      return;
    }
    let path: string;
    try {
      path = targetPath(request.url);
    } catch {
      response.writeHead(400).end();
      return;
    }

    const attemptId = `http-${++this.attempts}`;
    const started = performance.now();
    const elapsedMs = () => Math.max(0, Math.round(performance.now() - started));
    const observed: HttpObservation = {
      request_http_version: nodeHttpVersion(request.httpVersion),
    };
    let requestHead: [string, string][] = [];
    let responseHead: [string, string][] = [];
    let dispatched: Buffer | undefined;
    let finished = false;
    const start = () => {
      this.observe({
        version: 1,
        type: "http",
        phase: "start",
        attempt_id: attemptId,
        method,
        destination_class: "target",
      });
    };
    const finish = (details: {
      readonly outcome: TraceOutcome;
      readonly status?: number;
      readonly requestBytes?: number;
      readonly responseBytes?: number;
      readonly responseBody?: Buffer;
    }) => {
      if (finished) return;
      finished = true;
      this.observe({
        version: 1,
        type: "http",
        phase: "end",
        attempt_id: attemptId,
        method,
        destination_class: "target",
        outcome: details.outcome,
        duration_ms: elapsedMs(),
        ...(details.status === undefined ? {} : { status: details.status }),
        ...(details.requestBytes === undefined ? {} : { request_bytes: details.requestBytes }),
        ...(details.responseBytes === undefined ? {} : { response_bytes: details.responseBytes }),
      });
      if (this.onExchange) {
        try {
          const exchange = captureExchange(
            attemptId,
            this.targetOrigin + path,
            requestHead,
            dispatched,
            responseHead,
            details.responseBody,
            observed,
          );
          if (exchange) this.onExchange(exchange);
        } catch (error) {
          this.onFailure?.(error);
        }
      }
    };

    start();
    let body: Buffer = Buffer.alloc(0);
    if (method !== "GET" && method !== "HEAD") {
      try {
        body = await requestBody(request);
      } catch (error) {
        finish({
          outcome: this.access.signal.aborted
            ? "cancelled"
            : error instanceof Error && error.message === "Oversized request body"
              ? "error"
              : "transport_failure",
        });
        if (!response.headersSent) response.writeHead(400).end();
        return;
      }
    }
    const requestBytes = body.length;
    const headers = copyRequestHeaders(request.headers, this.ticket);
    if (method !== "GET" && method !== "HEAD") headers["origin"] = this.targetOrigin;
    if (body.length) headers["content-length"] = String(body.length);
    dispatched = body;
    requestHead = Object.entries(headers);

    let upstreamStatus: number | undefined;
    let upstreamBytes = 0;
    const payload = await new Promise<
      | {
          status: number;
          headers: IncomingHttpHeaders;
          body: Buffer;
        }
      | undefined
    >((resolve) => {
      let settled = false;
      const failUpstream = (error: unknown) => {
        if (settled) return;
        settled = true;
        finish({
          outcome: this.upstreamOutcome(error),
          ...(upstreamStatus === undefined ? {} : { status: upstreamStatus }),
          requestBytes,
          ...(upstreamStatus === undefined ? {} : { responseBytes: upstreamBytes }),
        });
        resolve(undefined);
      };
      try {
        const requestOptions = {
          hostname: this.upstream.hostname,
          port: this.upstream.port,
          method,
          path,
          agent: false,
          signal: AbortSignal.any([
            this.access.signal,
            AbortSignal.timeout(executionPolicy.forwarder_http_seconds * 1_000),
          ]),
          headers,
        };
        const replyHandler = (reply: IncomingMessage) => {
          observed.response_headers_ms = elapsedMs();
          observed.response_http_version = nodeHttpVersion(reply.httpVersion);
          for (let index = 0; index < reply.rawHeaders.length; index += 2) {
            responseHead.push([
              reply.rawHeaders[index]!.toLowerCase(),
              reply.rawHeaders[index + 1]!,
            ]);
          }
          upstreamStatus = typeof reply.statusCode === "number" ? reply.statusCode : undefined;
          let bytes = 0;
          const chunks: Buffer[] = [];
          reply.on("data", (chunk: unknown) => {
            if (!Buffer.isBuffer(chunk)) {
              reply.destroy(new Error("Invalid upstream body"));
              return;
            }
            bytes += chunk.length;
            upstreamBytes = bytes;
            if (bytes > maxResponseBytes) {
              reply.destroy(new Error("Oversized upstream body"));
              return;
            }
            chunks.push(chunk);
          });
          reply.once("error", failUpstream);
          reply.once("aborted", () => failUpstream(new Error("Response aborted")));
          reply.once("end", () => {
            if (settled) return;
            settled = true;
            const status = reply.statusCode ?? 502;
            upstreamStatus = status;
            upstreamBytes = bytes;
            const responseBody = Buffer.concat(chunks);
            finish({
              outcome: status >= 400 ? "http_error" : "success",
              status,
              requestBytes,
              responseBytes: bytes,
              responseBody,
            });
            resolve({
              status,
              headers: reply.headers,
              body: responseBody,
            });
          });
        };
        const upstream =
          this.upstream.protocol === "http"
            ? httpRequest(requestOptions, replyHandler)
            : httpsRequest(
                {
                  ...requestOptions,
                  family: 4,
                  lookup: (_host, _options, done) => done(null, "127.0.0.1", 4),
                  ca: this.ca,
                },
                replyHandler,
              );
        upstream.once("socket", (socket) => {
          // With agent: false each dispatch has its own socket. Node can start
          // connecting before this callback, so time only a fully observed TCP connect.
          let connecting: number | undefined;
          socket.once("connectionAttempt", () => {
            connecting = performance.now();
          });
          socket.once("connect", () => {
            observed.upstream_connection_id = ++this.connections;
            observed.upstream_connection_reused = false;
            if (connecting !== undefined)
              observed.tcp_connect_ms = Math.floor(performance.now() - connecting);
            if (socket instanceof TLSSocket) {
              socket.once("secureConnect", () => {
                const protocol = socket.getProtocol();
                if (protocol === "TLSv1.2") observed.upstream_tls_version = "TLS 1.2";
                if (protocol === "TLSv1.3") observed.upstream_tls_version = "TLS 1.3";
              });
            }
          });
        });
        upstream.once("error", failUpstream);
        upstream.end(body);
      } catch (error) {
        failUpstream(error);
      }
    });
    if (!payload) {
      if (!response.headersSent) response.writeHead(502).end();
      return;
    }
    const replyHeaders: Record<string, string | string[]> = {};
    for (const [name, value] of Object.entries(payload.headers)) {
      const lower = name.toLowerCase();
      if (hopByHop.has(lower) || lower === "content-length" || value === undefined) continue;
      if (lower === "location" && typeof value === "string") {
        replyHeaders[lower] = this.rewriteLocation(value);
      } else if (typeof value === "string" || Array.isArray(value)) {
        replyHeaders[lower] = value;
      }
    }
    replyHeaders["content-length"] = String(payload.body.length);
    response.writeHead(payload.status, replyHeaders);
    if (method === "HEAD") response.end();
    else response.end(payload.body);
  }

  private rewriteLocation(value: string) {
    try {
      const location = new URL(value, this.targetOrigin);
      if (location.origin !== this.targetOrigin || !this.localOrigin) return value;
      return new URL(location.pathname + location.search, this.localOrigin).href;
    } catch {
      return value;
    }
  }
}
