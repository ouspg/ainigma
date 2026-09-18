// Run after applying the worker-login stack:
//   npm --workspace infra/pulumi run worker-secrets:sync -- <staging|production>
// It reads that stack's encrypted output and updates one host-scoped SOPS file
// per worker without printing credentials. It does not provision DB roles.
import { join, relative } from "node:path";
import { pulumiDirectory, repositoryDirectory } from "../src/project-paths.ts";
import { readPulumiStackOutput } from "../src/pulumi-cli.ts";
import { syncWorkerSecretFiles } from "../src/worker-secret-files.ts";
import { workerEnvironment } from "../src/worker-secrets.ts";

const stack = process.argv[2];
if (!stack)
  throw new Error("Usage: npm run worker-secrets:sync -- <staging|production>");
workerEnvironment(stack);

for (const path of syncWorkerSecretFiles(
  readPulumiStackOutput(
    join(pulumiDirectory, "worker-logins"),
    stack,
    "workerSecrets",
    true,
  ),
  repositoryDirectory,
))
  process.stdout.write(`Updated ${relative(repositoryDirectory, path)}\n`);
