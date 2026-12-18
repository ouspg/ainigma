import { mkdtemp, rm, stat, writeFile } from "node:fs/promises";
import { connect, createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import type { HarnessRunContext } from "./adapter.ts";
import { proxyCaContainerPath, spawnHarness, TargetRelay } from "./podman.ts";

async function freeEcho() {
  const server = createServer((socket) => socket.pipe(socket));
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("No test address");
  return { server, port: address.port };
}

describe("Podman harness execution helpers", () => {
  afterEach(() => vi.unstubAllEnvs());

  it("relays target traffic only to the configured upstream", async () => {
    const echo = await freeEcho();
    const dir = await mkdtemp(join(tmpdir(), "ainigma-relay-"));
    const path = join(dir, "gateway.sock");
    const relay = await TargetRelay.start(path, { hostname: "127.0.0.1", port: echo.port });
    try {
      expect((await stat(path)).isSocket()).toBe(true);
      const socket = await new Promise<Socket>((resolve, reject) => {
        const client = connect(path);
        client.once("connect", () => resolve(client));
        client.once("error", reject);
      });
      const data = await new Promise<string>((resolve, reject) => {
        socket.once("data", (chunk) => resolve(chunk.toString()));
        socket.once("error", reject);
        socket.write("ping");
      });
      expect(data).toBe("ping");
      socket.destroy();
    } finally {
      await relay.close();
      await new Promise<void>((resolve) => echo.server.close(() => resolve()));
      await rm(dir, { recursive: true, force: true });
    }
  });

  it.each(["example.invalid/harness:1", "localhost/ainigma-range-harness:pinned"])(
    "isolates harness credentials and preserves private descriptors with %s",
    async (image) => {
      const dir = await mkdtemp(join(tmpdir(), "ainigma-fake-podman-"));
      const fake = join(dir, "podman.mjs");
      vi.stubEnv("RANGE_RUNNER_TOKEN", "test-token");
      vi.stubEnv("RANGE_DATABASE_URL", "test-database");
      vi.stubEnv("RANGE_AGENT_KEY", "test-key");
      vi.stubEnv("XDG_RUNTIME_DIR", dir);
      vi.stubEnv("CONTAINERS_CONF", join(dir, "containers.conf"));
      vi.stubEnv("TMPDIR", dir);
      await writeFile(
        fake,
        `#!/usr/bin/env node
console.log(JSON.stringify({ args: process.argv.slice(2), env: process.env }));
`,
        { mode: 0o755 },
      );
      try {
        const context = {
          runId: "test",
          workspace: dir,
          podman: {
            binary: fake,
            image,
            network: "ainigma-run-test",
            workspace: "/evaluation",
            proxyUrl: new URL("http://10.89.0.2:8080/"),
            proxyCaHostPath: join(dir, "ca.pem"),
            proxyCaContainerPath,
          },
        } as unknown as HarnessRunContext;
        const child = spawnHarness(
          {
            command: "/unused",
            args: [],
            podman: {
              command: ["node", "/harness/run.mjs"],
              mounts: [{ host: dir, target: "/harness", readOnly: true }],
            },
          },
          context,
        );
        let stdout = "";
        child.stdout?.on("data", (chunk) => (stdout += chunk));
        const code = await new Promise((resolve) => child.once("close", resolve));
        expect(code).toBe(0);
        const { args, env } = JSON.parse(stdout) as { args: string[]; env: NodeJS.ProcessEnv };
        expect(env).toMatchObject({
          HOME: process.env["HOME"],
          XDG_RUNTIME_DIR: dir,
          CONTAINERS_CONF: join(dir, "containers.conf"),
          TMPDIR: dir,
        });
        expect(stdout).not.toMatch(/RANGE_AGENT_KEY|RANGE_DATABASE_URL|RANGE_RUNNER_TOKEN/);
        expect(args).toContain("io.ainigma.runner.managed=v1");
        expect(args).toContain("--http-proxy=false");
        expect(args).toContain("--log-driver=none");
        expect(args).toContain("--memory=512m");
        expect(args).toContain("--cpus=1");
        expect(args).toContain("--preserve-fds");
        expect(args[args.indexOf("--preserve-fds") + 1]).toBe("3");
        expect(args[args.indexOf("--network") + 1]).toBe("ainigma-run-test");
        expect(args).toContain("HTTPS_PROXY=http://10.89.0.2:8080/");
        expect(args).toContain("HTTP_PROXY=http://10.89.0.2:8080/");
        expect(args).toContain(`NODE_EXTRA_CA_CERTS=${proxyCaContainerPath}`);
        if (image.startsWith("localhost/")) {
          expect(args).toContain("--pull=never");
          expect(args).toContain("/evaluation:rw,nosuid,nodev,size=64m,mode=0700");
          expect(args).not.toContain(`${dir}:/evaluation:rw`);
        } else {
          expect(args).toContain(`${dir}:/evaluation:rw`);
        }
        expect(args).toContain(`${dir}:/harness:ro`);
        expect(args).toContain(`${join(dir, "ca.pem")}:${proxyCaContainerPath}:ro`);
        expect(args).toContain(image);
        expect(args.slice(-2)).toEqual(["node", "/harness/run.mjs"]);
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
  );
});
