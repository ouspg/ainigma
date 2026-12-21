import { spawn, type ChildProcess } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, readdirSync, statSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { createServer, connect, isIP, type Server, type Socket } from "node:net";
import { fileURLToPath } from "node:url";
import { effectiveRunnerLimits } from "@ainigma/range-client";
import type {
  HarnessPodman,
  HarnessProxy,
  HarnessProbeContext,
  HarnessRunContext,
} from "./adapter.ts";
import type { ProbeLauncher } from "./probe.ts";
import { executionPolicy } from "./execution-policy.ts";
import { remainingMs } from "./lifecycle.ts";

export const defaultPodmanImage = "docker.io/library/node:24.22.3-bookworm-slim";
export const defaultProxyImage = "docker.io/library/node:24.22.3-bookworm-slim";
export const proxyCaContainerPath = "/run/ainigma-proxy-ca.pem";

const MAX_COMMAND_OUTPUT = 64 * 1024;
const runnerLabel = "io.ainigma.runner.managed=v1";
const deploymentLimits = effectiveRunnerLimits(executionPolicy);

export function harnessRuntime(options: { readonly binary?: string; readonly image?: string }) {
  const binary = options.binary ?? process.env["RANGE_PODMAN_BIN"] ?? "podman";
  const image = options.image ?? process.env["RANGE_PODMAN_IMAGE"] ?? defaultPodmanImage;
  if (!isSupportedPodmanImage(image)) throw new Error("Invalid Podman image");
  return { binary, image };
}

/** Podman needs the same rootless store, runtime and configuration for every call.
 * Never pass the runner's service token or database credentials to the engine. */
export function podmanEnvironment(): NodeJS.ProcessEnv {
  const { PATH, HOME, XDG_RUNTIME_DIR, CONTAINERS_CONF, TMPDIR } = process.env;
  return { PATH, HOME, XDG_RUNTIME_DIR, CONTAINERS_CONF, TMPDIR };
}

// Podman accepts whole seconds. The runner's cancellation signal still
// enforces the exact trial deadline while the container is running.
export function podmanTrialTimeoutSeconds(deadline: number) {
  return Math.ceil(remainingMs(deadline) / 1_000);
}

export function podmanRunArgs(
  image: string,
  name: string,
  timeoutSeconds: number,
  limits = deploymentLimits,
): string[] {
  if (
    !isSupportedPodmanImage(image) ||
    !validPodmanName(name) ||
    !Number.isSafeInteger(timeoutSeconds) ||
    timeoutSeconds <= 0
  )
    throw new Error("Invalid Podman run");
  return [
    "run",
    "--rm",
    "--name",
    name,
    "--label",
    runnerLabel,
    // Nix-built images are loaded locally by the service before it accepts work.
    ...(image.startsWith("localhost/") ? ["--pull=never"] : []),
    "--read-only",
    "--read-only-tmpfs=false",
    "--cap-drop",
    "ALL",
    "--security-opt",
    "no-new-privileges:true",
    "--security-opt",
    "label=disable",
    "--tmpfs",
    `/tmp:rw,nosuid,nodev,size=${limits.tmp_mib}m,mode=1777`,
    "--pids-limit",
    String(limits.pids),
    `--cpus=${limits.cpu_percent / 100}`,
    `--memory=${limits.memory_mib}m`,
    `--memory-swap=${limits.memory_mib}m`,
    "--log-driver=none",
    "--http-proxy=false",
    "--no-hosts",
    "--image-volume=ignore",
    "--no-healthcheck",
    `--timeout=${timeoutSeconds}`,
  ];
}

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

/** Only the sidecar mounts this socket's private directory. No host TCP port
 * or outbound container network is needed to reach the loopback gateway. */
export class TargetRelay {
  readonly #server: Server;
  readonly #sockets = new Set<Socket>();

  private constructor(server: Server, sockets: Set<Socket>) {
    this.#server = server;
    this.#sockets = sockets;
  }

  static async start(
    path: string,
    upstream: { hostname: string; port: number },
  ): Promise<TargetRelay> {
    // Linux sockaddr_un paths include a trailing NUL. Avoid silent truncation.
    if (Buffer.byteLength(path) > 107) throw new Error("Target relay path too long");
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
      client.setTimeout(60_000, cleanup);
      upstreamSocket.setTimeout(60_000, cleanup);
      client.pipe(upstreamSocket);
      upstreamSocket.pipe(client);
    });
    server.maxConnections = 128;
    await new Promise<void>((resolve, reject) => {
      const onError = () => reject(new Error("Cannot bind target relay"));
      server.once("error", onError);
      server.listen(path, () => {
        server.off("error", onError);
        resolve();
      });
    });
    return new TargetRelay(server, sockets);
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
      env: podmanEnvironment(),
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
      finish(
        new Error(
          `Podman command timed out after ${executionPolicy.runner_command_seconds} seconds.`,
        ),
      );
    }, executionPolicy.runner_command_seconds * 1_000);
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
  const name = `ainigma-run-${randomUUID()}`;
  if (!validPodmanName(name)) throw new Error("Invalid Podman network name");
  await podmanCommand(binary, [
    "network",
    "create",
    "--internal",
    "--disable-dns",
    "--opt",
    "isolate=strict",
    "--label",
    runnerLabel,
    name,
  ]);
  return {
    binary,
    name,
    async remove() {
      await podmanCommand(binary, ["network", "rm", "-f", name]).catch(() => undefined);
    },
  };
}

/** Return the proxy address only on this run's internal network. */
export async function proxyContainerAddress(
  binary: string,
  network: string,
  container: string,
): Promise<string> {
  if (!validPodmanName(network) || !validPodmanName(container))
    throw new Error("Invalid Podman name");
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
  if (typeof address !== "string" || !isIP(address)) throw new Error("Proxy address missing");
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

function proxyEnvironment(podman?: HarnessPodman, host?: HarnessProxy): NodeJS.ProcessEnv {
  const ca = podman?.proxyCaContainerPath ?? host?.caCertPath;
  const url = podman?.proxyUrl.href ?? host?.url.href;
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
  // The packaged harness bundles its policy. The source entry imports this
  // one file outside its directory, so never mount the entire client tree.
  if (resolve(script) === fileURLToPath(new URL("./custom-harness.ts", import.meta.url))) {
    const policy = "../../../cyber-range/client/src/execution-policy.json";
    mounts.push({
      host: fileURLToPath(new URL(policy, import.meta.url)),
      target: resolve("/harness", policy),
      readOnly: true,
    });
  }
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
export function spawnHarness(
  launcher: ProbeLauncher,
  context: HarnessRunContext | HarnessProbeContext,
): ChildProcess & { removeContainer?: () => Promise<void> } {
  const trial = "runId" in context ? context : undefined;
  const env: NodeJS.ProcessEnv = {
    ...launcher.env,
    ...proxyEnvironment(trial?.podman, trial?.proxy),
  };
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

  const { binary } = context.podman;
  const image = spec.image ?? context.podman.image;
  const name = `ainigma-harness-${randomUUID()}`;
  const podman = trial?.podman;
  const limits = podman ? podman.limits : deploymentLimits;
  const workspace = podman?.workspace ?? "/evaluation";
  const mounts: PodmanMount[] = [...(spec.mounts ?? [])];
  if (podman)
    mounts.push({
      host: podman.proxyCaHostPath,
      target: podman.proxyCaContainerPath,
      readOnly: true,
    });
  const args = [
    ...podmanRunArgs(image, name, podman ? podmanTrialTimeoutSeconds(podman.deadline) : 15, limits),
    "-i",
    "--preserve-fds",
    "3",
    "--network",
    podman?.network ?? "none",
    ...(podman ? ["--dns=none"] : []),
    "--workdir",
    workspace,
  ];
  // The packaged harness needs no files from the host workspace. Bound all
  // writes, including shell output, independently of the host filesystem.
  if (image.startsWith("localhost/"))
    args.push("--tmpfs", `${workspace}:rw,nosuid,nodev,size=${limits.tmp_mib}m,mode=0700`);
  else mounts.push({ host: context.workspace, target: workspace, readOnly: false });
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
  const child = spawn(binary, args, {
    env: podmanEnvironment(),
    stdio: [...stdio],
  });
  // Killing the Podman CLI alone can leave conmon holding the private pipes.
  return Object.assign(child, { removeContainer: () => removePodmanContainer(binary, name) });
}

export function isSupportedPodmanImage(image: string): boolean {
  return /^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$/.test(image);
}
