import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { dirname, join, relative } from "node:path";
import type { DeploymentEnvironment } from "./deployment.ts";

function sopsConfigPath(root: string, environment: DeploymentEnvironment) {
  const configName = environment === "staging" ? ".sops.yaml" : ".sops.production.yaml";
  return join(root, "infra", configName);
}

function runSops(
  root: string,
  environment: DeploymentEnvironment,
  args: string[],
  stdin: string,
) {
  try {
    return execFileSync("sops", args, {
      cwd: root,
      input: stdin,
      encoding: "utf8",
      env: { ...process.env, SOPS_CONFIG: sopsConfigPath(root, environment) },
      stdio: ["pipe", "pipe", "pipe"],
    });
  } catch {
    throw new Error(`sops ${args[0]} failed`);
  }
}

export function setEncryptedValue(
  root: string,
  path: string,
  key: string,
  value: string,
  environment: DeploymentEnvironment,
) {
  if (existsSync(path)) {
    runSops(
      root,
      environment,
      [
        "set",
        "--idempotent",
        "--value-stdin",
        path,
        `[${JSON.stringify(key)}]`,
      ],
      JSON.stringify(value),
    );
    return;
  }
  mkdirSync(dirname(path), { recursive: true });
  const encrypted = runSops(
    root,
    environment,
    [
      "encrypt",
      "--filename-override",
      relative(root, path),
      "--input-type",
      "yaml",
      "--output-type",
      "yaml",
      "/dev/stdin",
    ],
    `${key}: ${JSON.stringify(value)}\n`,
  );
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, encrypted, { flag: "wx", mode: 0o600 });
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}
