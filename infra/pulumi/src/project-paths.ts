import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const pulumiDirectory = fileURLToPath(new URL("..", import.meta.url));
export const infrastructureDirectory = resolve(pulumiDirectory, "..");
export const repositoryDirectory = resolve(infrastructureDirectory, "..");

export function resolveBaseImagePath(configuredPath?: string) {
  return resolve(
    infrastructureDirectory,
    configuredPath ?? "nix/result/ainigma-nixos-csc-pouta.qcow2",
  );
}
