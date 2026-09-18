// Run after applying the main infrastructure stack:
//   npm --workspace infra/pulumi run front-secrets:sync -- <stack>
// It deploys only the bcrypt htpasswd line to front-host SOPS; retrieve the
// generated plaintext password separately and store it in a password manager.
import { execFileSync } from "node:child_process";
import { dirname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { deploymentStack } from "../src/deployment.ts";
import { syncFrontBasicAuthSecret } from "../src/front-secrets.ts";

const stack = process.argv[2];
if (!stack) throw new Error("Usage: npm run front-secrets:sync -- <stack>");
deploymentStack(stack);

const pulumiRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const repositoryRoot = resolve(pulumiRoot, "../..");
let output: string;
try {
  output = execFileSync(
    "pulumi",
    [
      "stack",
      "output",
      "frontBasicAuthSecret",
      "--stack",
      stack,
      "--show-secrets",
      "--json",
      "--non-interactive",
      "--color",
      "never",
    ],
    {
      cwd: pulumiRoot,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
} catch {
  throw new Error(`Could not read front secrets from stack ${stack}`);
}

const path = syncFrontBasicAuthSecret(
  JSON.parse(output) as unknown,
  repositoryRoot,
);
process.stdout.write(`Updated ${relative(repositoryRoot, path)}\n`);
