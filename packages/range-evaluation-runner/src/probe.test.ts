import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";
import { probeHarness } from "./probe.ts";

const entry = fileURLToPath(new URL("./custom-harness.ts", import.meta.url));

describe("harness availability probe", () => {
  it("accepts a real ACP v2 harness", async () => {
    await expect(probeHarness({ command: process.execPath, args: [entry] }, 5_000)).resolves.toBe(
      true,
    );
  }, 10_000);

  it("accepts a v2 peer without custom capability metadata and lets adapters validate their own", async () => {
    const missing = `console.log(JSON.stringify({jsonrpc:"2.0",id:1,result:{
      protocolVersion:2,info:{name:"unknown",version:"1"},capabilities:{session:{}}
    }}));`;
    await expect(
      probeHarness({ command: process.execPath, args: ["--eval", missing] }, 5_000),
    ).resolves.toBe(true);
    await expect(
      probeHarness(
        { command: process.execPath, args: ["--eval", missing] },
        {
          timeoutMs: 5_000,
          validate: (result) => {
            const session = result.capabilities?.["session"];
            const meta =
              session && typeof session === "object"
                ? (session as Record<string, unknown>)["_meta"]
                : undefined;
            return Boolean(
              meta &&
              typeof meta === "object" &&
              (meta as Record<string, unknown>)["ainigma.dev/private-result"] === 1,
            );
          },
        },
      ),
    ).resolves.toBe(false);
  }, 10_000);

  it("rejects protocol v1, malformed responses and exiting peers", async () => {
    const v1 = `console.log(JSON.stringify({jsonrpc:"2.0",id:1,result:{
      protocolVersion:1,info:{name:"old",version:"1"},capabilities:{session:{_meta:{"ainigma.dev/private-result":1}}}
    }}));`;
    const malformed = `console.log("not-json");`;
    for (const script of [v1, malformed, `process.exit(2)`]) {
      await expect(
        probeHarness({ command: process.execPath, args: ["--eval", script] }, 5_000),
      ).resolves.toBe(false);
    }
  }, 15_000);
});
