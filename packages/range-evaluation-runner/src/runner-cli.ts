import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readFileSync } from "node:fs";
import { z } from "zod";
import { createCustomHarnessAdapter } from "./adapters/custom.ts";
import { runClaimLoop } from "./loop.ts";
import { harnessRuntime, isSupportedPodmanImage } from "./podman.ts";
import { resolveProxyBinary, type ProxyOptions, type ProxyRouteRule } from "./proxy.ts";
import { maxRunnerConcurrency, runnerConcurrency, runRunnerService } from "./service.ts";
import {
  defaultAdapters,
  runAssignedTrial,
  runStandalone,
  type HarnessLauncher,
  type StandalonePodmanOptions,
} from "./standalone.ts";

interface Arguments {
  claimRequest: string;
  explicitClaimRequest: boolean;
  harnesses: Record<string, HarnessLauncher>;
  probe?: string;
  ca?: Buffer;
  proxy?: ProxyOptions;
  noProxy?: boolean;
  podman?: StandalonePodmanOptions;
  watch: boolean;
  service?: { concurrency: number };
  pollIntervalMs: number;
}

const usage = `Usage: runner-cli [options]

Environment:
  RANGE_AGENT_KEY          Agent key issued by an operator (required unless --service)
  RANGE_RUNNER_TOKEN       64-hex trusted runner token (required with --service)
  RANGE_RUNNER_API_PORT    Loopback range API port for --service (default RANGE_AGENT_API_PORT)
  RANGE_RUNNER_CONCURRENCY Simultaneous --service trials per process (1-${maxRunnerConcurrency}, default ${runnerConcurrency()})
  RANGE_AGENT_API_PORT     Loopback range API port, 880, 55400 or 55411 (default 55400)
  RANGE_GATEWAY_CERT       Optional CA certificate path for the local target gateway
  RANGE_PROXY_BIN          Optional path to ainigma-range-proxy (auto-detected when installed)

Options:
  --claim-request <uuid>   Stable claim request ID for the first claim (default random UUID)
  --watch                  Keep claiming queued trials until interrupted
  --service                Lease queued evaluation work from the API until interrupted
  --poll-interval-ms <ms>  Delay between empty claims or failed iterations (default 2000)
  --harness-entry <id>=<path>
                           Node.js ACP v2 harness entry for a harness ID
  --harness-executable <id>=<path>
                           Executable ACP v2 harness or bridge for a harness ID
  --ca <path>              CA certificate path for the target gateway
  --proxy-bin <path>       Proxy sidecar executable (default: built sidecar or PATH)
  --proxy-listen <addr>    Proxy listen address (default 127.0.0.1:0)
  --proxy-provider <host[:port][=mitm]>
                           Allow a provider destination; repeatable
  --proxy-external <host[:port][=mitm]>
                           Allow an external destination; repeatable, MITM opt-in
  --no-proxy               Use the legacy in-process forwarder instead of the sidecar
  --podman                 Run the harness in an isolated Podman container
  --podman-image <image>   Harness container image (enables Podman execution)
  --podman-proxy-image <image>
                           Proxy sidecar container image
  --podman-network <name>  Podman network with outbound access for the sidecar
  --podman-bin <path>      Podman executable
  --probe <harness-id>     Perform an ACP v2 initialization probe and exit
  --help`;

function parseHarness(value: string): [string, string] {
  const index = value.indexOf("=");
  if (index <= 0 || index === value.length - 1) throw new Error("Invalid harness option");
  const id = value.slice(0, index);
  const path = value.slice(index + 1);
  if (!/^[a-z][a-z0-9._-]{0,63}$/.test(id) || !path.startsWith("/"))
    throw new Error("Invalid harness option");
  return [id, path];
}

function parseProxyRule(value: string): ProxyRouteRule {
  let spec = value;
  let mitm = false;
  if (spec.endsWith("=mitm")) {
    mitm = true;
    spec = spec.slice(0, -5);
  }
  const match = /^(\*\.)?([a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?)(?::(\d{1,5}))?$/i.exec(spec);
  if (!match?.[2]) throw new Error("Invalid proxy route");
  const port = match[3] === undefined ? 443 : Number(match[3]);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("Invalid proxy route");
  return {
    host: (match[1] ?? "") + match[2].toLowerCase(),
    port,
    mitm,
  };
}

function parseArguments(argv: readonly string[]): Arguments | "help" {
  let claimRequest: string = randomUUID();
  let explicitClaimRequest = false;
  let watch = false;
  let service = false;
  let pollIntervalMs = 2_000;
  const harnesses: Record<string, HarnessLauncher> = {};
  let caPath: string | undefined;
  let probe: string | undefined;
  let proxyBin: string | undefined;
  let proxyListen: string | undefined;
  let noProxy = false;
  let podmanEnabled = false;
  let podmanImage: string | undefined;
  let podmanProxyImage: string | undefined;
  let podmanNetwork: string | undefined;
  let podmanBin: string | undefined;
  const providers: ProxyRouteRule[] = [];
  const external: ProxyRouteRule[] = [];
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index];
    const value = () => {
      index++;
      const next = argv[index];
      if (next === undefined) throw new Error("Missing option value");
      return next;
    };
    switch (arg) {
      case "--":
        break;
      case "--help":
      case "-h":
        return "help";
      case "--claim-request": {
        const request = value();
        if (!z.uuid().lowercase().safeParse(request).success)
          throw new Error("Invalid claim request ID");
        claimRequest = request;
        explicitClaimRequest = true;
        break;
      }
      case "--watch":
        watch = true;
        break;
      case "--service":
        service = true;
        break;
      case "--poll-interval-ms": {
        const interval = Number(value());
        if (!Number.isSafeInteger(interval) || interval < 50 || interval > 600_000)
          throw new Error("Invalid poll interval");
        pollIntervalMs = interval;
        break;
      }
      case "--harness-entry": {
        const [id, path] = parseHarness(value());
        harnesses[id] = { command: process.execPath, args: [path] };
        break;
      }
      case "--harness-executable": {
        const [id, path] = parseHarness(value());
        harnesses[id] = { command: path, args: [] };
        break;
      }
      case "--ca":
        caPath = value();
        if (!caPath.startsWith("/")) throw new Error("Invalid CA path");
        break;
      case "--proxy-bin":
        proxyBin = value();
        if (!proxyBin.startsWith("/")) throw new Error("Invalid proxy binary path");
        break;
      case "--proxy-listen":
        proxyListen = value();
        if (!/^(?:\[[0-9a-fA-F:]+\]|[0-9a-fA-F.:]+):\d{1,5}$/.test(proxyListen))
          throw new Error("Invalid proxy listen address");
        break;
      case "--proxy-provider":
        providers.push(parseProxyRule(value()));
        break;
      case "--proxy-external":
        external.push(parseProxyRule(value()));
        break;
      case "--no-proxy":
        noProxy = true;
        break;
      case "--podman":
        podmanEnabled = true;
        break;
      case "--podman-image":
        podmanEnabled = true;
        podmanImage = value();
        if (!isSupportedPodmanImage(podmanImage)) throw new Error("Invalid Podman image");
        break;
      case "--podman-proxy-image":
        podmanEnabled = true;
        podmanProxyImage = value();
        if (!isSupportedPodmanImage(podmanProxyImage)) throw new Error("Invalid Podman image");
        break;
      case "--podman-network":
        podmanEnabled = true;
        podmanNetwork = value();
        if (!/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$/.test(podmanNetwork))
          throw new Error("Invalid Podman network");
        break;
      case "--podman-bin":
        podmanEnabled = true;
        podmanBin = value();
        if (!podmanBin.startsWith("/")) throw new Error("Invalid Podman path");
        break;
      case "--probe": {
        const id = value();
        if (!/^[a-z][a-z0-9._-]{0,63}$/.test(id)) throw new Error("Invalid harness ID");
        probe = id;
        break;
      }
      default:
        throw new Error("Unknown argument");
    }
  }
  const podman: StandalonePodmanOptions | undefined = podmanEnabled
    ? {
        ...(podmanImage === undefined ? {} : { image: podmanImage }),
        ...(podmanProxyImage === undefined ? {} : { proxyImage: podmanProxyImage }),
        ...(podmanNetwork === undefined ? {} : { network: podmanNetwork }),
        ...(podmanBin === undefined ? {} : { binary: podmanBin }),
      }
    : undefined;
  if (probe !== undefined)
    return {
      claimRequest,
      explicitClaimRequest,
      harnesses,
      probe,
      watch: false,
      pollIntervalMs,
      ...(podman === undefined ? {} : { podman }),
    };
  if (service && watch) throw new Error("Conflicting runner modes");
  if (service && explicitClaimRequest) throw new Error("Invalid service claim option");
  const concurrency = service ? runnerConcurrency(process.env["RANGE_RUNNER_CONCURRENCY"]) : 1;
  if (concurrency > 1 && !podmanEnabled && proxyListen && !proxyListen.endsWith(":0"))
    throw new Error("Parallel runner slots require an ephemeral host proxy port");
  if (noProxy && (proxyBin || proxyListen || providers.length || external.length))
    throw new Error("Conflicting proxy options");
  if (noProxy && podmanEnabled) throw new Error("Podman harness execution requires the proxy");
  const proxyRequested =
    proxyBin !== undefined ||
    proxyListen !== undefined ||
    providers.length > 0 ||
    external.length > 0;
  const proxy: ProxyOptions | undefined =
    proxyRequested && !noProxy
      ? {
          ...(proxyBin === undefined ? {} : { binary: proxyBin }),
          ...(proxyListen === undefined ? {} : { listen: proxyListen }),
          ...(providers.length ? { providers } : {}),
          ...(external.length ? { external } : {}),
        }
      : undefined;
  if (!service && !process.env["RANGE_AGENT_KEY"]) throw new Error("Missing agent key");
  const caFile = caPath ?? process.env["RANGE_GATEWAY_CERT"];
  return {
    claimRequest,
    explicitClaimRequest,
    harnesses,
    watch,
    ...(service ? { service: { concurrency } } : {}),
    pollIntervalMs,
    ...(caFile === undefined ? {} : { ca: readFileSync(caFile) }),
    ...(proxy === undefined ? {} : { proxy }),
    ...(noProxy ? { noProxy: true } : {}),
    ...(podman === undefined ? {} : { podman }),
  };
}

if (import.meta.main) {
  let parsed: Arguments | "help";
  try {
    parsed = parseArguments(process.argv.slice(2));
  } catch {
    process.stderr.write(usage + "\n");
    process.exitCode = 2;
    parsed = "help";
  }
  if (parsed === "help") {
    process.stdout.write(usage + "\n");
  } else if (parsed.probe !== undefined) {
    const launcher = parsed.harnesses[parsed.probe];
    const override = launcher
      ? createCustomHarnessAdapter({ id: parsed.probe, launcher })
      : undefined;
    const adapter = override ?? defaultAdapters[parsed.probe];
    if (!adapter) {
      process.stderr.write("Unknown harness\n");
      process.exitCode = 1;
    } else {
      const workspace = await mkdtemp(join(tmpdir(), "ainigma-probe-"));
      try {
        const available = await adapter.probe({
          workspace,
          signal: AbortSignal.timeout(10_000),
          ...(parsed.podman ? { podman: harnessRuntime(parsed.podman) } : {}),
        });
        process.stdout.write(available ? "available\n" : "unavailable\n");
        process.exitCode = available ? 0 : 1;
      } finally {
        await rm(workspace, { recursive: true, force: true }).catch(() => undefined);
      }
    }
  } else {
    const key = parsed.service ? undefined : process.env["RANGE_AGENT_KEY"]!;
    const token = parsed.service ? process.env["RANGE_RUNNER_TOKEN"] : undefined;
    if (parsed.service && !token) throw new Error("Missing runner token");
    const controller = new AbortController();
    const stop = () => controller.abort();
    process.once("SIGINT", stop);
    process.once("SIGTERM", stop);
    try {
      let proxy: ProxyOptions | undefined;
      if (!parsed.noProxy) {
        if (parsed.proxy) {
          const binary = resolveProxyBinary(parsed.proxy.binary);
          if (!binary) throw new Error("Proxy sidecar unavailable");
          proxy = { ...parsed.proxy, binary };
        } else {
          // Prefer the sidecar whenever a built/installed binary is present.
          const binary = resolveProxyBinary();
          if (binary) proxy = { binary };
        }
      }
      if (parsed.podman && !proxy) throw new Error("Podman harness execution requires the proxy");
      const base = {
        harnesses: parsed.harnesses,
        onTelemetryNotice: (message: string) => process.stderr.write(message + "\n"),
        ...(parsed.ca === undefined ? {} : { ca: parsed.ca }),
        ...(proxy === undefined ? {} : { proxy }),
        ...(parsed.podman === undefined ? {} : { podman: parsed.podman }),
      };
      if (parsed.service) {
        await runRunnerService({
          token: token!,
          concurrency: parsed.service.concurrency,
          intervalMs: parsed.pollIntervalMs,
          signal: controller.signal,
          run: (key, trial, signal) => runAssignedTrial({ ...base, key }, trial, signal),
          onResult: (result) => {
            process.stdout.write(JSON.stringify(result) + "\n");
          },
          onError: (stage) => {
            process.stderr.write(`Evaluation runner ${stage} failed\n`);
          },
        });
      } else if (parsed.watch) {
        await runClaimLoop({
          ...(parsed.explicitClaimRequest ? { requestId: parsed.claimRequest } : {}),
          intervalMs: parsed.pollIntervalMs,
          signal: controller.signal,
          claim: (requestId, signal) => runStandalone({ ...base, key: key!, requestId }, signal),
          onResult: (result) => {
            if (result !== null) process.stdout.write(JSON.stringify(result) + "\n");
          },
          onError: () => {
            if (!controller.signal.aborted)
              process.stderr.write("Evaluation runner iteration failed\n");
          },
        });
      } else {
        const result = await runStandalone(
          { ...base, key: key!, requestId: parsed.claimRequest },
          controller.signal,
        );
        process.stdout.write(JSON.stringify(result) + "\n");
      }
    } catch {
      process.stderr.write("Evaluation runner failed\n");
      process.exitCode = 1;
    } finally {
      process.off("SIGINT", stop);
      process.off("SIGTERM", stop);
    }
  }
}
