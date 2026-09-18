// Run after applying the main infrastructure stack:
//   npm --workspace infra/pulumi run front-secrets:sync -- <stack>
// It deploys only the bcrypt htpasswd line to front-host SOPS; retrieve the
// generated plaintext password separately and store it in a password manager.
import { relative } from "node:path";
import { deploymentStack } from "../src/deployment.ts";
import { syncFrontBasicAuthSecret } from "../src/front-secrets.ts";
import { pulumiDirectory, repositoryDirectory } from "../src/project-paths.ts";
import { readPulumiStackOutput } from "../src/pulumi-cli.ts";

const stack = process.argv[2];
if (!stack) throw new Error("Usage: npm run front-secrets:sync -- <stack>");
deploymentStack(stack);

const path = syncFrontBasicAuthSecret(
  readPulumiStackOutput(pulumiDirectory, stack, "frontBasicAuthSecret", true),
  repositoryDirectory,
);
process.stdout.write(`Updated ${relative(repositoryDirectory, path)}\n`);
