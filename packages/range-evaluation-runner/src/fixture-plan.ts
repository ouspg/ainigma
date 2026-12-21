import { randomUUID } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { vi } from "vite-plus/test";

// Both harnesses exercise actual stdio, exit status and environment isolation.
// No network or provider account is used.
export function fixturePlan(dir: string) {
  const binary = join(dir, "ainigma-range-api");
  const owner = randomUUID();
  const log = join(dir, "calls");
  vi.stubEnv("RANGE_API_BIN", binary);
  vi.stubEnv("RANGE_DATABASE_URL", "fixture-database");
  vi.stubEnv("RANGE_CATALOG_OWNER", owner);

  async function script(body: string) {
    await writeFile(
      binary,
      `#!${process.execPath}
const { appendFileSync } = require("node:fs");
const { text } = require("node:stream/consumers");
// macOS adds this key at startup even when the parent passes an empty environment.
const envKeys = Object.keys(process.env).filter(
  key => process.platform !== "darwin" || key !== "__CF_USER_TEXT_ENCODING",
);
if (process.argv.length !== 3 || process.argv[2] !== "plan" ||
    process.env.RANGE_CATALOG_OWNER !== "${owner}" ||
    process.env.RANGE_DATABASE_URL !== "fixture-database" ||
    envKeys.sort().join() !== "RANGE_CATALOG_OWNER,RANGE_DATABASE_URL")
  process.exit(1);
setTimeout(() => process.exit(1), 15_000).unref();
text(process.stdin).then(raw => {
  const request = JSON.parse(raw);
  process.stderr.write("fixture-private-diagnostic");
  ${body}
  appendFileSync(${JSON.stringify(log)}, JSON.stringify({ pid: process.pid, request }) + "\\n");
});
`,
      { mode: 0o700 },
    );
  }

  const reply = (value: unknown) =>
    script(`process.stdout.write(${JSON.stringify(JSON.stringify(value))});`);
  async function calls() {
    return (await readFile(log, "utf8"))
      .trimEnd()
      .split("\n")
      .map((line) => JSON.parse(line) as { pid: number; request: unknown });
  }
  return { binary, script, reply, calls };
}
