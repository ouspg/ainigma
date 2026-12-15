import { randomUUID } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import {
  chatgptVault,
  maxProfileBytes,
  rangeApiBinary,
  UnconfirmedVaultWrite,
} from "./chatgpt-vault.ts";

describe("private Vault command", () => {
  const owner = randomUUID();
  let dir: string;
  let binary: string;
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "vault-command-"));
    binary = join(dir, "ainigma-range-api");
    vi.stubEnv("RANGE_API_BIN", binary);
    vi.stubEnv("RANGE_DATABASE_URL", "fixture-database");
    vi.stubEnv("RANGE_CATALOG_OWNER", owner);
    vi.stubEnv("PGPASSWORD", "private");
    vi.stubEnv("OPENAI_API_KEY", "private");
  });
  afterEach(async () => {
    vi.unstubAllEnvs();
    await rm(dir, { recursive: true, force: true });
  });

  const fixture = (body: string) =>
    writeFile(binary, "#!" + process.execPath + "\n" + body, { mode: 0o700 });

  it("uses only the trusted binary, fixed command, two settings and private pipes", async () => {
    await fixture(`
      const { text } = require("node:stream/consumers");
      if (process.argv.length !== 3 || process.argv[2] !== "vault-chatgpt" ||
          process.env.RANGE_CATALOG_OWNER !== "${owner}" ||
          process.env.RANGE_DATABASE_URL !== "fixture-database" ||
          Object.keys(process.env).sort().join() !== "RANGE_CATALOG_OWNER,RANGE_DATABASE_URL") process.exit(1);
      text(process.stdin).then(raw => {
        const request = JSON.parse(raw);
        if (request.action === "read") {
          process.stdout.write(JSON.stringify({profile: "previous"}));
        } else if (request.action === "write" && request.profile === "next") {
          process.stdout.write(JSON.stringify({saved: request.expected === "previous"}));
        }
      });
    `);
    const vault = chatgptVault();
    vi.stubEnv("RANGE_CATALOG_OWNER", randomUUID());
    vi.stubEnv("RANGE_DATABASE_URL", "wrong-destination");
    const prior = await vault.read();
    await vault.write(prior, "next");
    await expect(vault.write(null, "next")).rejects.toThrow("profile changed");
  });

  it("rejects missing settings and relative executables", () => {
    vi.stubEnv("RANGE_API_BIN", undefined);
    vi.stubEnv("CARGO_TARGET_DIR", dir);
    expect(rangeApiBinary()).toBe(join(dir, "debug", "ainigma-range-api"));
    vi.stubEnv("RANGE_API_BIN", "./range-api");
    expect(rangeApiBinary).toThrow("absolute");
    vi.stubEnv("RANGE_API_BIN", binary);
    vi.stubEnv("RANGE_CATALOG_OWNER", "invalid");
    expect(chatgptVault).toThrow("settings");
    vi.stubEnv("RANGE_CATALOG_OWNER", owner);
    vi.stubEnv("RANGE_DATABASE_URL", undefined);
    expect(chatgptVault).toThrow("settings");
  });

  it("bounds and validates replies and discards private diagnostics", async () => {
    const vault = chatgptVault();
    for (const script of [
      'process.stdout.write("private"); process.stderr.write("private"); process.exitCode = 1',
      'process.stdout.write("private")',
      'process.stdout.write("x".repeat(2 * 1024 * 1024 + 1))',
      'process.stdout.write(JSON.stringify({profile:null, extra:"private"}))',
      `process.stdout.write(JSON.stringify({profile:"x".repeat(${maxProfileBytes + 1})}))`,
    ]) {
      await fixture(script);
      await expect(vault.read()).rejects.toThrow(
        /^(ChatGPT Vault command failed|Invalid Vault response)$/,
      );
    }
    await fixture('process.stdout.write(JSON.stringify({saved:"true"}))');
    await expect(vault.write(null, "next")).rejects.toBeInstanceOf(UnconfirmedVaultWrite);
    await fixture("process.exitCode = 1");
    await expect(vault.write("previous", "next")).rejects.toBeInstanceOf(UnconfirmedVaultWrite);
  });

  it("cancels a stuck read without returning child or abort diagnostics", async () => {
    await fixture('process.stderr.write("private"); setInterval(() => {}, 1000)');
    const controller = new AbortController();
    const read = chatgptVault().read(controller.signal);
    controller.abort(new Error("private"));
    await expect(read).rejects.toThrow(/^ChatGPT Vault command failed$/);
  });
});
