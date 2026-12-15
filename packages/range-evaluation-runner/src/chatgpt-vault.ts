import { execFile } from "node:child_process";
import { isAbsolute, join } from "node:path";
import { z } from "zod";

export const maxProfileBytes = 256 * 1024;
const maxMessageBytes = 2 * 1024 * 1024;
const profileText = z.string().refine((value) => Buffer.byteLength(value) <= maxProfileBytes);
const readResult = z.strictObject({ profile: profileText.nullable() });
const writeResult = z.strictObject({ saved: z.boolean() });

export function rangeApiBinary() {
  const binary =
    process.env["RANGE_API_BIN"] ??
    join(process.env["CARGO_TARGET_DIR"] ?? "", "debug", "ainigma-range-api");
  if (!isAbsolute(binary)) throw new Error("An absolute range API binary path is required");
  return binary;
}

type Request = { action: "read" } | { action: "write"; expected: string | null; profile: string };

export class UnconfirmedVaultWrite extends Error {}

// Pin the trusted executable and destination for an entire locked operation.
// Only stdin and stdout carry profiles. Never propagate child diagnostics,
// command errors or JSON parse errors, which can include private data.
export function chatgptVault() {
  const binary = rangeApiBinary();
  const owner = process.env["RANGE_CATALOG_OWNER"];
  const url = process.env["RANGE_DATABASE_URL"];
  if (!url || !owner || !z.guid().safeParse(owner).success)
    throw new Error("Missing or invalid ChatGPT Vault settings");
  const env = { RANGE_DATABASE_URL: url, RANGE_CATALOG_OWNER: owner };

  async function command(request: Request, signal?: AbortSignal): Promise<unknown> {
    try {
      signal?.throwIfAborted();
      const input = JSON.stringify(request);
      if (Buffer.byteLength(input) > maxMessageBytes) throw new Error("Oversized Vault command");
      const output = await new Promise<Buffer>((resolve, reject) => {
        const child = execFile(
          binary,
          ["vault-chatgpt"],
          {
            env,
            encoding: "buffer",
            signal,
            timeout: 6_000,
            killSignal: "SIGKILL",
            maxBuffer: maxMessageBytes,
          },
          (error, stdout) => (error ? reject(error) : resolve(stdout)),
        );
        child.stdin!.once("error", () => {
          child.kill("SIGKILL");
          reject(new Error("Broken Vault pipe"));
        });
        child.stdin!.end(input);
      });
      return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(output));
    } catch {
      throw new Error("ChatGPT Vault command failed");
    }
  }

  return {
    owner,
    async read(signal?: AbortSignal) {
      const result = readResult.safeParse(await command({ action: "read" }, signal));
      if (!result.success) throw new Error("Invalid Vault response");
      return result.data.profile;
    },
    // Always finish a bounded commit, even if a caller cancelled after the
    // provider had already rotated a single-use token or confirmed revocation.
    async write(expected: string | null, profile: string) {
      if (!profileText.safeParse(profile).success) throw new Error("Invalid Vault profile");
      // A broken pipe or malformed reply cannot establish whether the write
      // committed. An explicit conflict, on the other hand, is final.
      const reply = await command({ action: "write", expected, profile }).catch(() => undefined);
      const result = writeResult.safeParse(reply);
      if (!result.success) throw new UnconfirmedVaultWrite("Invalid Vault response");
      if (!result.data.saved) throw new Error("ChatGPT Vault profile changed");
    },
  };
}
