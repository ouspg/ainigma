import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { dirname, relative } from "node:path";

function runSops(root: string, args: string[], stdin: string) {
  try {
    return execFileSync("sops", args, {
      cwd: root,
      input: stdin,
      encoding: "utf8",
      env: { ...process.env, SOPS_CONFIG: `${root}/infra/.sops.yaml` },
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
) {
  if (existsSync(path)) {
    runSops(
      root,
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
