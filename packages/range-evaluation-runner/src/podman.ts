import { spawn, type ChildProcess } from "node:child_process";
import { existsSync, readdirSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { createServer, connect, type Server, type Socket } from "node:net";
import type { HarnessRunContext } from "./adapter.ts";
import type { ProbeLauncher } from "./probe.ts";

export const defaultPodmanImage = "docker.io/library/node:24.22.3-bookworm-slim";
export const defaultProxyImage = "docker.io/library/node:24.22.3-bookworm-slim";
export const proxyCaContainerPath = "/run/ainigma-proxy-ca.pem";

const MAX_COMMAND_OUTPUT = 64 * 1024;
const PODMAN_TIMEOUT_MS = 20_000;

export interface PodmanMount {
  readonly host: string;
  readonly target: string;
  readonly readOnly?: boolean;
}

export interface PodmanHarnessSpec {
  readonly image?: string;
  readonly command: readonly string[];
  readonly args?: readonly string[];
  readonly mounts?: readonly PodmanMount[];
}

export interface PodmanNetwork {
  readonly binary: string;
  readonly name: string;
  remove(): Promise<void>;
}

/** A runner-local TCP relay used only so the proxy container can reach the loopback target gateway. */
export class TargetRelay {
  readonly #server: Server;
  readonly #sockets = new Set<Socket>();
  readonly #port: number;

  private constructor(server: Server, port: number, sockets: Set<Socket>) {
    this.#server = server;
    this.#port = port;
    this.#sockets = sockets;
  }

  static async start(upstream: { hostname: string; port: number }): Promise<TargetRelay> {
    const sockets = new Set<Socket>();
    const server = createServer((client) => {
      const upstreamSocket = connect({ host: upstream.hostname, port: upstream.port });
      sockets.add(client);
      sockets.add(upstreamSocket);
      const cleanup = () => {
        sockets.delete(client);
        sockets.delete(upstreamSocket);
        client.destroy();
        upstreamSocket.destroy();
      };
      client.once("error", cleanup);
      upstreamSocket.once("error", cleanup);
      client.once("close", cleanup);
      upstreamSocket.once("close", cleanup);
      client.pipe(upstreamSocket);
      upstreamSocket.pipe(client);
    });
    await new Promise<void>((resolve, reject) => {
      const onError = () => reject(new Error("Cannot bind target relay"));
      server.once("error", onError);
      server.listen(0, "0.0.0.0", () => {
        server.off("error", onError);
        resolve();
      });
    });
    const address = server.address();
    if (!address || typeof address === "string") throw new Error("Target relay did not bind");
    return new TargetRelay(server, address.port, sockets);
  }

  get port(): number {
    return this.#port;
  }

  async close(): Promise<void> {
    for (const socket of this.#sockets) socket.destroy();
    this.#sockets.clear();
    await new Promise<void>((resolve) => this.#server.close(() => resolve()));
  }
}

function validPodmanName(value: string): boolean {
  return /^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$/.test(value);
}

/** Run a short Podman management command without exposing raw stderr. */
export async function podmanCommand(
  binary: string,
  args: readonly string[],
): Promise<{ stdout: string; stderr: string }> {
  return new Promise((resolve, reject) => {
    const child = spawn(binary, args, {
      env: { PATH: process.env["PATH"] ?? "", HOME: process.env["HOME"] ?? "/tmp" },
      stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    let bytes = 0;
    const finish = (error?: Error) => {
      clearTimeout(timer);
      if (error) reject(error);
      else resolve({ stdout, stderr });
    };
    const timer = setTimeout(() => {
      child.kill("SIGKILL");
      finish(new Error("Podman command timed out"));
    }, PODMAN_TIMEOUT_MS);
    child.once("error", () => finish(new Error("Podman unavailable")));
    child.once("close", (code) => {
      if (code === 0) finish();
      else finish(new Error(`Podman command failed (${code ?? "signal"})`));
    });
    const append = (target: "out" | "err") => (chunk: unknown) => {
      if (typeof chunk !== "string" && !Buffer.isBuffer(chunk)) return;
      const text = typeof chunk === "string" ? chunk : chunk.toString("utf8");
      bytes += Buffer.byteLength(text);
      if (bytes > MAX_COMMAND_OUTPUT) {
        child.kill("SIGKILL");
        finish(new Error("Podman command output limit"));
        return;
      }
      if (target === "out") stdout += text;
      else stderr += text;
    };
    child.stdout.on("data", append("out"));
    child.stderr.on("data", append("err"));
  });
}

export async function createPodmanNetwork(binary: string): Promise<PodmanNetwork> {
  const suffix = Math.random().toString(16).slice(2, 10);
  const name = `ainigma-run-${suffix}`;
  if (!validPodmanName(name)) throw new Error("Invalid Podman network name");
  await podmanCommand(binary, ["network", "create", "--internal", name]);
  return {
    binary,
    name,
    async remove() {
      await podmanCommand(binary, ["network", "rm", "-f", name]).catch(() => undefined);
    },
  };
}

/** Attach the proxy container to the isolated harness network and return its address there. */
export async function connectProxyContainer(
  binary: string,
  network: string,
  container: string,
): Promise<string> {
  if (!validPodmanName(network) || !validPodmanName(container))
    throw new Error("Invalid Podman name");
  await podmanCommand(binary, ["network", "connect", network, container]);
  const { stdout } = await podmanCommand(binary, [
    "inspect",
    container,
    "--format",
    "{{json .NetworkSettings.Networks}}",
  ]);
  let networks: unknown;
  try {
    networks = JSON.parse(stdout);
  } catch {
    throw new Error("Invalid Podman inspect output");
  }
  if (!networks || typeof networks !== "object") throw new Error("Missing proxy container network");
  const networkInfo = (networks as Record<string, unknown>)[network];
  if (!networkInfo || typeof networkInfo !== "object") throw new Error("Proxy network missing");
  const address = (networkInfo as { readonly IPAddress?: unknown }).IPAddress;
  if (typeof address !== "string" || !address) throw new Error("Proxy address missing");
  return address;
}

export async function removePodmanContainer(binary: string, container: string): Promise<void> {
  if (!validPodmanName(container)) return;
  await podmanCommand(binary, ["rm", "-f", container]).catch(() => undefined);
}

function findUp(start: string, relative: string): string | undefined {
  let current = start;
  for (;;) {
    const candidate = join(current, relative);
    if (existsSync(candidate)) return candidate;
    const parent = dirname(current);
    if (parent === current) return undefined;
    current = parent;
  }
}

function safeEnv(key: string, value: string): string {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key) || value.includes("\0"))
    throw new Error("Invalid harness environment");
  return `${key}=${value}`;
}

function proxyEnvironment(context: HarnessRunContext): NodeJS.ProcessEnv {
  const ca = context.podman?.proxyCaContainerPath ?? context.proxy?.caCertPath;
  const url = context.podman?.proxyUrl.href ?? context.proxy?.url.href;
  if (!ca || !url) return {};
  return {
    HTTP_PROXY: url,
    HTTPS_PROXY: url,
    http_proxy: url,
    https_proxy: url,
    ALL_PROXY: url,
    NO_PROXY: "127.0.0.1,localhost,::1",
    no_proxy: "127.0.0.1,localhost,::1",
    NODE_USE_ENV_PROXY: "1",
    NODE_EXTRA_CA_CERTS: ca,
    SSL_CERT_FILE: ca,
    REQUESTS_CA_BUNDLE: ca,
    CURL_CA_BUNDLE: ca,
  };
}

function findNodeModules(start: string): string | undefined {
  let current = start;
  let fallback: string | undefined;
  for (;;) {
    const candidate = join(current, "node_modules");
    if (existsSync(candidate)) {
      fallback ??= candidate;
      try {
        // Workspace package-local node_modules may contain only .bin; keep
        // searching upward for a directory that actually provides packages.
        if (readdirSync(candidate).some((entry) => !entry.startsWith("."))) return candidate;
      } catch {
        return candidate;
      }
    }
    const parent = dirname(current);
    if (parent === current) return fallback;
    current = parent;
  }
}

function autoNodeMounts(script: string): {
  readonly mounts: PodmanMount[];
  readonly command: string[];
} {
  if (!existsSync(script) || !statSync(script).isFile())
    throw new Error("Podman harness entry is unavailable");
  const directory = dirname(script);
  const basename = script.slice(directory.length + (directory.endsWith("/") ? 0 : 1));
  const mounts: PodmanMount[] = [{ host: directory, target: "/harness", readOnly: true }];
  const modules = findNodeModules(directory);
  if (modules && !modules.startsWith(`${directory}/`))
    mounts.push({ host: modules, target: "/node_modules", readOnly: true });
  const manifest = findUp(directory, "package.json");
  if (manifest && !manifest.startsWith(`${directory}/`))
    mounts.push({ host: manifest, target: "/package.json", readOnly: true });
  return { mounts, command: ["node", `/harness/${basename}`] };
}

/**
 * Spawn the harness locally or inside an isolated Podman container. The
 * container receives only the workspace, the harness entry (read-only), the
 * proxy CA certificate, and proxy/network environment.
 */
export function spawnHarness(launcher: ProbeLauncher, context: HarnessRunContext): ChildProcess {
  const env: NodeJS.ProcessEnv = { ...launcher.env, ...proxyEnvironment(context) };
  const stdio = ["pipe", "pipe", "ignore", "pipe", "pipe", "pipe"] as const;
  if (!context.podman) {
    return spawn(launcher.command, [...launcher.args], {
      env,
      cwd: launcher.cwd ?? context.workspace,
      stdio: [...stdio],
    });
  }

  const spec: PodmanHarnessSpec =
    launcher.podman ??
    (() => {
      if (launcher.command !== process.execPath || launcher.args.length !== 1)
        throw new Error("No Podman harness command configured");
      const derived = autoNodeMounts(launcher.args[0]!);
      return { command: derived.command, mounts: derived.mounts };
    })();

  const image = spec.image ?? context.podman.image;
  const mounts: PodmanMount[] = [
    { host: context.workspace, target: context.podman.workspace, readOnly: false },
    {
      host: context.podman.proxyCaHostPath,
      target: context.podman.proxyCaContainerPath,
      readOnly: true,
    },
    ...(spec.mounts ?? []),
  ];
  const args = [
    "run",
    "--rm",
    "-i",
    "--preserve-fds",
    "3",
    "--network",
    context.podman.network,
    "--read-only",
    "--cap-drop",
    "ALL",
    "--security-opt",
    "no-new-privileges:true",
    "--security-opt",
    "label=disable",
    "--tmpfs",
    "/tmp:rw,size=64m",
    "--pids-limit",
    "256",
    "--workdir",
    context.podman.workspace,
  ];
  for (const mount of mounts) {
    args.push("-v", `${mount.host}:${mount.target}:${mount.readOnly === false ? "rw" : "ro"}`);
  }
  const containerEnv: Record<string, string> = {
    PATH: "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    HOME: "/tmp",
    ...Object.fromEntries(
      Object.entries(env)
        .filter((entry): entry is [string, string] => typeof entry[1] === "string")
        .map(([key, value]) => [key, value]),
    ),
  };
  for (const [key, value] of Object.entries(containerEnv)) args.push("-e", safeEnv(key, value));
  args.push(image, ...spec.command, ...(spec.args ?? []));
  return spawn(context.podman.binary, args, {
    env: { PATH: process.env["PATH"] ?? "" },
    stdio: [...stdio],
  });
}

export function isSupportedPodmanImage(image: string): boolean {
  return /^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$/.test(image);
}
