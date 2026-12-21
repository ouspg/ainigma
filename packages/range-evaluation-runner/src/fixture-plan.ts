import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { vi } from "vite-plus/test";
import type { PlanAuthorization } from "./chatgpt.ts";

export const fixtureOperator = {
  kind: "operator",
  access_token: "fixture-supabase-access",
} as const satisfies PlanAuthorization;

// Both harnesses exercise actual stdio, exit status and environment isolation.
// No network or provider account is used.
export function fixturePlan(dir: string) {
  const binary = join(dir, "ainigma-range-api");
  const log = join(dir, "calls");
  vi.stubEnv("RANGE_API_BIN", binary);
  vi.stubEnv("RANGE_DATABASE_URL", "fixture-database");
  vi.stubEnv("RANGE_SUPABASE_URL", "fixture-supabase-url");
  vi.stubEnv("RANGE_PUBLISHABLE_KEY", "fixture-supabase-key");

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
    process.env.RANGE_DATABASE_URL !== "fixture-database")
  process.exit(1);
setTimeout(() => process.exit(1), 15_000).unref();
text(process.stdin).then(raw => {
  const { authorization, request } = JSON.parse(raw);
  const operator = authorization.kind === "operator";
  if (envKeys.sort().join() !== (operator
        ? "RANGE_DATABASE_URL,RANGE_PUBLISHABLE_KEY,RANGE_SUPABASE_URL" : "RANGE_DATABASE_URL") ||
      operator && (process.env.RANGE_SUPABASE_URL !== "fixture-supabase-url" ||
        process.env.RANGE_PUBLISHABLE_KEY !== "fixture-supabase-key" ||
        authorization.access_token !== "${fixtureOperator.access_token}"))
    process.exit(1);
  process.stderr.write("fixture-private-diagnostic");
  ${body}
  appendFileSync(${JSON.stringify(log)}, JSON.stringify({ pid: process.pid, authorization, request }) + "\\n");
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
      .map(
        (line) =>
          JSON.parse(line) as {
            pid: number;
            authorization: PlanAuthorization;
            request: unknown;
          },
      );
  }
  return { binary, script, reply, calls };
}
