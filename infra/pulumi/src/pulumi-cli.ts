import { execFileSync } from "node:child_process";

export function readPulumiStackOutput(
  directory: string,
  stack: string,
  output: string,
  showSecrets = false,
): unknown {
  const args = [
    "stack",
    "output",
    output,
    "--stack",
    stack,
    "--json",
    "--non-interactive",
    "--color",
    "never",
  ];
  if (showSecrets) args.push("--show-secrets");
  try {
    return JSON.parse(
      execFileSync("pulumi", args, {
        cwd: directory,
        encoding: "utf8",
        stdio: ["ignore", "pipe", "pipe"],
      }),
    ) as unknown;
  } catch (cause) {
    throw new Error(`Could not read Pulumi output ${output} from ${stack}`, {
      cause,
    });
  }
}
