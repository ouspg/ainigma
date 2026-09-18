// Run after applying the worker-login stack:
//   npm --workspace infra/pulumi run worker-secrets:sync -- <staging|production>
// It reads that stack's encrypted output and updates one host-scoped SOPS file
// per worker without printing credentials. It does not provision DB roles.
import { execFileSync } from "node:child_process";
import { dirname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { syncWorkerSecretFiles } from "../src/worker-secret-files.ts";
import { workerEnvironment } from "../src/worker-secrets.ts";

const stack = process.argv[2];
if (!stack)
  throw new Error("Usage: npm run worker-secrets:sync -- <staging|production>");
workerEnvironment(stack);

const pulumiRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const repositoryRoot = resolve(pulumiRoot, "../..");
let output: string;
try {
  output = execFileSync(
    "pulumi",
    [
      "stack",
      "output",
      "workerSecrets",
      "--stack",
      stack,
      "--show-secrets",
      "--json",
      "--non-interactive",
      "--color",
      "never",
    ],
    {
      cwd: `${pulumiRoot}/worker-logins`,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
} catch {
  throw new Error(
    `Could not read encrypted outputs from worker-login stack ${stack}`,
  );
}

for (const path of syncWorkerSecretFiles(
  JSON.parse(output) as unknown,
  repositoryRoot,
))
  process.stdout.write(`Updated ${relative(repositoryRoot, path)}\n`);
