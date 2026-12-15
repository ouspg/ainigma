// Generate before opening the destination so a failed CLI never truncates it.
import { execFileSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { repository } from "./projects.mjs";

const schema = process.argv[2];
if (schema !== "private" && schema !== "public") throw new Error("Expected public or private");
const types = execFileSync(
  "supabase",
  ["gen", "types", "--lang", "typescript", "--schema", schema],
  {
    cwd: repository,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "inherit"],
    timeout: 120_000,
    maxBuffer: 4 * 1024 * 1024,
  },
);
if (!types.includes("export type Database")) throw new Error("Missing generated database types");
writeFileSync(
  repository + "packages/supabase-types/src/database." + schema + ".types.ts",
  types.replace(/[ \t]+$/gm, ""),
);
