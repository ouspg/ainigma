import { spawn, type ChildProcessByStdio } from "node:child_process";
import { constants as fsConstants } from "node:fs";
import { accessSync, existsSync, statSync } from "node:fs";
import { chmod, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { delimiter, isAbsolute, join } from "node:path";
import type { Readable } from "node:stream";
import { rootCertificates } from "node:tls";
import { fileURLToPath } from "node:url";
import { z } from "zod";
import type { components } from "@ainigma/range-client";
import type { TrialContainer } from "./adapter.ts";
import { executionPolicy } from "./execution-policy.ts";
import { frames, readFrame } from "./frames.ts";
import { ingressTicketSchema, instanceSchema, targetUrl } from "./lifecycle.ts";
import { httpDetailsSchema, type HttpExchange } from "./http-capture.ts";
import {
  podmanEnvironment,
  podmanRunArgs,
  podmanTrialTimeoutSeconds,
  proxyContainerAddress,
  removePodmanContainer,
  TargetRelay,
} from "./podman.ts";
import {
  maxTraceSequence,
  traceMethod,
  traceOutcome,
  type HarnessActivityRecord,
} from "./trace.ts";

type Api = components["schemas"];

const traceToken = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/);
const count = z.int().nonnegative().max(maxTraceSequence);
const proxyRoute = z.enum(["target", "provider", "external", "denied"]);
const proxyHost = z
  .string()
  .min(1)
  .max(253)
  .regex(/^[a-z0-9:.-]+$/);

const listenAddress = z
  .string()
  .min(3)
  .max(64)
  .refine((value) => {
    try {
      const url = new URL(`http://${value}`);
      return (
        !url.username &&
        !url.password &&
        !url.search &&
        !url.hash &&
        url.pathname === "/" &&
        url.host === value
      );
    } catch {
      return false;
    }
  });

export const proxyEventSchema = z.discriminatedUnion("event", [
  z.strictObject({
    event: z.literal("ready"),
    version: z.literal(1),
    listen: listenAddress,
  }),
  z.strictObject({
    event: z.literal("http_start"),
    version: z.literal(1),
    attempt_id: traceToken,
    route: proxyRoute,
    method: traceMethod,
    host: proxyHost.optional(),
    mitm: z.boolean(),
  }),
  z
    .strictObject({
      event: z.literal("http_end"),
      version: z.literal(1),
      attempt_id: traceToken,
      route: proxyRoute,
      method: traceMethod,
      host: proxyHost.optional(),
      status: z.int().min(100).max(599).optional(),
      outcome: traceOutcome,
      duration_ms: count,
      request_bytes: count.optional(),
      response_bytes: count.optional(),
      http_details: httpDetailsSchema.optional(),
    })
    .refine(
      (event) =>
        event.http_details === undefined || event.route === "target" || event.route === "external",
    )
    .refine(
      (event) =>
        event.http_details?.response_headers_ms === undefined ||
        event.http_details.response_headers_ms <= event.duration_ms,
    ),
]);

export type ProxyEvent = z.output<typeof proxyEventSchema>;
export type ProxyRoute = z.output<typeof proxyRoute>;
type ProxyChild = ChildProcessByStdio<null, Readable, Readable>;

export interface ProxyRouteRule {
  readonly host: string;
  readonly port?: number;
  readonly mitm?: boolean;
}

export interface ProxyOptions {
  /** Absolute path to `ainigma-range-proxy`. Auto-detected when omitted. */
  readonly binary?: string;
  /** `host:port` or `host:port=mitm`. */
  readonly listen?: string;
  readonly providers?: readonly ProxyRouteRule[];
  readonly external?: readonly ProxyRouteRule[];
  /** Internal upstream override for tests. Production uses the target gateway. */
  readonly upstream?: { readonly hostname: string; readonly port: number };
  /** Optional hook for a future separate general-proxy store. */
  readonly onEvent?: (event: ProxyEvent) => void;
}

export interface ProxyContainerOptions extends TrialContainer {
  readonly defaultNetwork: string;
  readonly harnessNetwork: string;
  readonly containerName: string;
  readonly containerDir: string;
}

export interface TargetProxyOptions {
  readonly instance: ReturnType<typeof instanceSchema.parse>;
  readonly ticket: ReturnType<typeof ingressTicketSchema.parse>;
  readonly gatewayCa: Buffer;
  readonly options: ProxyOptions;
  readonly signal: AbortSignal;
  readonly onActivity: (record: HarnessActivityRecord) => void;
  readonly onExchange?: (exchange: HttpExchange) => void;
  /** Suspend the private event pipe while queued evidence is being delivered. */
  readonly waitForCapacity?: () => Promise<void> | undefined;
  readonly onFailure?: (error: unknown) => void;
  /** Run the proxy alongside the isolated harness on its internal network. */
  readonly container?: ProxyContainerOptions;
}

function destinationClass(route: ProxyRoute): Api["DestinationClass"] {
  switch (route) {
    case "target":
      return "target";
    case "provider":
      return "provider";
    case "external":
      return "external";
    case "denied":
      return "unknown";
  }
}

function mapEvent(event: Exclude<ProxyEvent, { event: "ready" }>): HarnessActivityRecord {
  const attempt_id = `px-${event.attempt_id}`;
  const destination_class = destinationClass(event.route);
  if (event.event === "http_start") {
    return {
      version: 1,
      type: "http",
      phase: "start",
      attempt_id,
      method: event.method,
      destination_class,
    };
  }
  return {
    version: 1,
    type: "http",
    phase: "end",
    attempt_id,
    method: event.method,
    destination_class,
    outcome: event.outcome,
    duration_ms: event.duration_ms,
    ...(event.status === undefined ? {} : { status: event.status }),
    ...(event.request_bytes === undefined ? {} : { request_bytes: event.request_bytes }),
    ...(event.response_bytes === undefined ? {} : { response_bytes: event.response_bytes }),
  };
}

function executable(path: string): boolean {
  try {
    if (!statSync(path).isFile()) return false;
    accessSync(path, fsConstants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/** Resolve the sidecar binary without inheriting credentials from the runner. */
export function resolveProxyBinary(explicit?: string): string | undefined {
  if (explicit !== undefined) {
    if (!isAbsolute(explicit) || !executable(explicit)) throw new Error("Invalid proxy binary");
    return explicit;
  }
  const configured = process.env["RANGE_PROXY_BIN"];
  if (configured) {
    if (!isAbsolute(configured) || !executable(configured))
      throw new Error("Invalid RANGE_PROXY_BIN");
    return configured;
  }
  const candidates: string[] = [];
  const target = process.env["CARGO_TARGET_DIR"];
  if (target) candidates.push(join(target, "debug", "ainigma-range-proxy"));
  const repo = fileURLToPath(new URL("../../../", import.meta.url));
  candidates.push(join(repo, "target", "debug", "ainigma-range-proxy"));
  for (const directory of (process.env["PATH"] ?? "").split(delimiter)) {
    if (directory) candidates.push(join(directory, "ainigma-range-proxy"));
  }
  return candidates.find(executable);
}

function normalizedListenUrl(listen: string): URL {
  const url = new URL(`http://${listen}/`);
  if (url.hostname === "0.0.0.0") url.hostname = "127.0.0.1";
  if (url.hostname === "[::]") url.hostname = "[::1]";
  return url;
}

/**
 * Runner-owned proxy sidecar. Its private config carries the ingress ticket and
 * target gateway CA; the harness receives only the proxy URL and the public
 * ephemeral MITM CA certificate path.
 */
export class TargetProxy {
  readonly #child: ProxyChild;
  readonly #dir: string;
  readonly #closed: Promise<void>;
  readonly #signal: AbortSignal;
  readonly #abort: () => void;
  readonly #listen: string;
  readonly #url: URL;
  readonly #caCertPath: string;
  readonly #ticketPath: string;
  readonly #container: ProxyContainerOptions | undefined;
  readonly #relay: TargetRelay | undefined;
  #paused = false;
  #closePromise: Promise<void> | undefined;

  private constructor(
    child: ProxyChild,
    dir: string,
    listen: string,
    url: URL,
    caCertPath: string,
    ticketPath: string,
    exited: Promise<void>,
    input: AsyncIterable<unknown>,
    options: TargetProxyOptions,
    container: ProxyContainerOptions | undefined,
    relay: TargetRelay | undefined,
  ) {
    this.#child = child;
    this.#dir = dir;
    this.#listen = listen;
    this.#url = url;
    this.#caCertPath = caCertPath;
    this.#ticketPath = ticketPath;
    this.#signal = options.signal;
    const drained = this.#readEvents(input, options).catch(() => {
      if (!this.#signal.aborted) options.onFailure?.(new Error("Invalid proxy event"));
    });
    this.#closed = Promise.all([exited, drained]).then(() => undefined);
    this.#container = container;
    this.#relay = relay;
    this.#abort = () => {
      if (this.#child.exitCode === null && this.#child.signalCode === null)
        this.#child.kill("SIGTERM");
    };
    this.#signal.addEventListener("abort", this.#abort, { once: true });
    if (this.#signal.aborted) this.#abort();
  }

  // Pull one complete record at a time. Pausing an event listener alone would
  // still process every line already in the current stdout chunk.
  async #readEvents(input: AsyncIterable<unknown>, options: TargetProxyOptions) {
    for await (const raw of input) {
      if (options.signal.aborted) return;
      const parsed = proxyEventSchema.safeParse(raw);
      if (!parsed.success || parsed.data.event === "ready") throw new Error("Invalid proxy event");
      const event = parsed.data;
      try {
        // General observers only receive lifecycle metadata.
        if (event.event === "http_end") {
          const { http_details: _details, ...metadata } = event;
          options.options.onEvent?.(metadata);
        } else options.options.onEvent?.(event);
      } catch {
        // A general observer must not alter the run or proxy.
      }
      const activity = mapEvent(event);
      options.onActivity(activity);
      if (event.event === "http_end" && event.http_details)
        options.onExchange?.({ ...event.http_details, attempt_id: activity.attempt_id });
      const pause = options.waitForCapacity?.();
      if (pause) {
        this.#paused = true;
        try {
          await pause;
        } finally {
          this.#paused = false;
        }
      }
    }
  }

  static async start(options: TargetProxyOptions): Promise<TargetProxy> {
    const binary = resolveProxyBinary(options.options.binary);
    if (!binary) throw new Error("Proxy sidecar binary unavailable");
    if (!options.gatewayCa.length) throw new Error("Missing target gateway CA");
    const dir = await mkdtemp(join(tmpdir(), "ainigma-proxy-"));
    await chmod(dir, 0o700);
    const caCertPath = join(dir, "proxy-ca.pem");
    const gatewayCaPath = join(dir, "gateway-ca.pem");
    const configPath = join(dir, "config.json");
    const ticketPath = join(dir, "ticket");
    const container = options.container;
    const containerDir = container?.containerDir ?? "/run/ainigma/proxy";
    const proxyCaConfigPath = container ? `${containerDir}/proxy-ca.pem` : caCertPath;
    const gatewayCaConfigPath = container ? `${containerDir}/gateway-ca.pem` : gatewayCaPath;
    const configConfigPath = container ? `${containerDir}/config.json` : configPath;
    let child: ProxyChild | undefined;
    let relay: TargetRelay | undefined;
    try {
      await writeFile(gatewayCaPath, options.gatewayCa, { mode: 0o600 });
      const upstream = options.options.upstream ?? { hostname: "127.0.0.1", port: 55401 };
      if (container) relay = await TargetRelay.start(join(dir, "gateway.sock"), upstream);
      const config = {
        listen: options.options.listen ?? (container ? "0.0.0.0:0" : "127.0.0.1:0"),
        ca_cert_path: proxyCaConfigPath,
        target: {
          origin: targetUrl(options.instance),
          ticket: options.ticket,
          ...(container
            ? { upstream_socket: `${containerDir}/gateway.sock` }
            : { upstream_host: upstream.hostname, upstream_port: upstream.port }),
          upstream_ca_path: gatewayCaConfigPath,
        },
        providers: (options.options.providers ?? []).map((rule) => ({
          host: rule.host,
          port: rule.port ?? 443,
          mitm: rule.mitm ?? false,
        })),
        external: (options.options.external ?? []).map((rule) => ({
          host: rule.host,
          port: rule.port ?? 443,
          mitm: rule.mitm ?? false,
        })),
      };
      await writeFile(configPath, JSON.stringify(config), { mode: 0o600 });
      await writeFile(ticketPath, options.ticket, { mode: 0o600 });
      if (container) {
        const outbound = config.providers.length > 0 || config.external.length > 0;
        const args = [
          ...podmanRunArgs(
            container.image,
            container.containerName,
            podmanTrialTimeoutSeconds(container.deadline),
            container.limits,
          ),
          "--network",
          container.harnessNetwork,
          ...(outbound ? ["--network", container.defaultNetwork] : ["--dns=none"]),
          "-v",
          `${dir}:${container.containerDir}:rw`,
          "-v",
          `${binary}:/run/ainigma/proxy-bin:ro`,
          // Only the generic development image needs host Nix libraries.
          ...(!container.image.startsWith("localhost/") && existsSync("/nix/store")
            ? ["-v", "/nix/store:/nix/store:ro"]
            : []),
          container.image,
          "/run/ainigma/proxy-bin",
          "--config",
          configConfigPath,
        ];
        child = spawn(container.binary, args, {
          env: podmanEnvironment(),
          stdio: ["ignore", "pipe", "pipe"],
        }) as ProxyChild;
      } else {
        child = spawn(binary, ["--config", configPath], {
          env: { PATH: process.env["PATH"] ?? "" },
          stdio: ["ignore", "pipe", "pipe"],
        });
      }
      const spawned = child;
      if (!spawned) throw new Error("Proxy sidecar failed to start");
      spawned.stderr.resume();
      const input = frames(spawned.stdout, 192 * 1024);
      const exited = new Promise<void>((resolve) => {
        spawned.once("close", (_code, signal) => {
          if (signal === "SIGKILL" && !options.signal.aborted)
            options.onFailure?.(new Error("Proxy terminated before draining telemetry"));
          resolve();
        });
        spawned.once("error", () => resolve());
      });
      const parent = options.signal;
      if (parent.aborted) throw new Error("Proxy sidecar cancelled");
      const startup = Promise.withResolvers<never>();
      const abort = () => startup.reject(new Error("Proxy sidecar cancelled"));
      const failed = () => startup.reject(new Error("Proxy sidecar failed to start"));
      const timer = setTimeout(
        () =>
          startup.reject(
            new Error(
              `Proxy sidecar startup timed out after ${executionPolicy.runner_proxy_start_seconds} seconds.`,
            ),
          ),
        executionPolicy.runner_proxy_start_seconds * 1_000,
      );
      spawned.once("error", failed);
      parent.addEventListener("abort", abort, { once: true });
      const first = await Promise.race([
        readFrame(input).catch(() => {
          throw new Error("Invalid proxy event");
        }),
        startup.promise,
      ]).finally(() => {
        clearTimeout(timer);
        parent.removeEventListener("abort", abort);
        spawned.off("error", failed);
      });
      const parsed = proxyEventSchema.safeParse(first);
      if (!parsed.success) throw new Error("Invalid proxy event");
      const ready = parsed.data;
      if (ready.event !== "ready") throw new Error("Proxy sidecar skipped ready event");
      const proxyCaPem = await readFile(caCertPath, "utf8").catch(() => {
        throw new Error("Proxy sidecar did not write its CA certificate");
      });
      // Harnesses need to trust both the ephemeral MITM CA and public roots:
      // non-MITM provider/external tunnels still present their real certificate.
      const harnessCaPath = join(dir, "harness-ca.pem");
      await writeFile(harnessCaPath, [proxyCaPem.trim(), ...rootCertificates].join("\n") + "\n", {
        mode: 0o600,
      });
      let url = normalizedListenUrl(ready.listen);
      if (container) {
        const address = await proxyContainerAddress(
          container.binary,
          container.harnessNetwork,
          container.containerName,
        );
        const port = new URL(`http://${ready.listen}/`).port;
        if (!port) throw new Error("Proxy sidecar did not report a port");
        const host = address.includes(":") ? `[${address}]` : address;
        url = new URL(`http://${host}:${port}/`);
      }
      return new TargetProxy(
        spawned,
        dir,
        ready.listen,
        url,
        harnessCaPath,
        ticketPath,
        exited,
        input,
        options,
        container,
        relay,
      );
    } catch (error) {
      if (child && child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
      await relay?.close();
      if (container) await removePodmanContainer(container.binary, container.containerName);
      await rm(dir, { recursive: true, force: true }).catch(() => undefined);
      throw error;
    }
  }

  get listen(): string {
    return this.#listen;
  }

  get caCertPath(): string {
    return this.#caCertPath;
  }

  get ticketPath(): string {
    return this.#ticketPath;
  }

  get url(): URL {
    return this.#url;
  }

  async updateTicket(ticket: string): Promise<void> {
    const parsed = ingressTicketSchema.parse(ticket);
    const temporary = `${this.#ticketPath}.tmp`;
    await writeFile(temporary, parsed, { mode: 0o600 });
    await rename(temporary, this.#ticketPath);
  }

  async close(): Promise<void> {
    if (this.#closePromise) return this.#closePromise;
    this.#closePromise = (async () => {
      this.#signal.removeEventListener("abort", this.#abort);
      if (this.#child.exitCode === null && this.#child.signalCode === null) {
        this.#child.kill("SIGTERM");
        // The private pipe can be blocked on a bounded API retry. Give the
        // child a chance to finish writing once the reader resumes.
        const timer = setInterval(() => {
          if (this.#paused && !this.#signal.aborted) return;
          if (this.#child.exitCode === null && this.#child.signalCode === null)
            this.#child.kill("SIGKILL");
        }, 1_500);
        await this.#closed;
        clearInterval(timer);
      } else {
        await this.#closed;
      }
      await this.#relay?.close();
      if (this.#container)
        await removePodmanContainer(this.#container.binary, this.#container.containerName);
      await rm(this.#dir, { recursive: true, force: true }).catch(() => undefined);
    })();
    return this.#closePromise;
  }
}
