// Publish a rebuilt NixOS image deliberately:
//   npm --workspace infra/pulumi run base-image:publish -- --stack staging
// Normal Pulumi updates never read the local QCOW2.
import { execFileSync } from "node:child_process";
import { parseArgs } from "node:util";
import { deploymentStack } from "../src/deployment.ts";
import { hashImage, validateImageDigests } from "../src/image.ts";
import { pulumiDirectory, resolveBaseImagePath } from "../src/project-paths.ts";
import { readPulumiStackOutput } from "../src/pulumi-cli.ts";
import { isRecord } from "../src/validation.ts";

const usage =
  "Usage: npm run base-image:publish -- --stack <staging|production> [--image <path>]";
const { values } = parseArgs({
  args: process.argv.slice(2),
  options: { stack: { type: "string" }, image: { type: "string" } },
  strict: true,
});
if (!values.stack) throw new Error(usage);
const stack = deploymentStack(values.stack);
const project = "ainigma-infrastructure";
const imageUrn = `urn:pulumi:${stack}::${project}::openstack:images/image:Image::ainigma-nixos-csc-pouta`;

const stackConfig = readConfig();
const configuredPath = configValue(stackConfig, "baseImagePath");
const resolvedImagePath = resolveBaseImagePath(values.image ?? configuredPath);
const next = await hashImage(resolvedImagePath);
const previous = readConfiguredDigests(stackConfig);

try {
  execFileSync(
    "pulumi",
    [
      "up",
      "--stack",
      stack,
      "--refresh",
      "--target",
      imageUrn,
      "--config",
      `${project}:baseImageSha256=${next.sha256}`,
      "--config",
      `${project}:baseImageMd5=${next.md5}`,
    ],
    { cwd: pulumiDirectory, stdio: "inherit" },
  );
} catch (error) {
  if (!stateUsesSha256(next.sha256)) {
    if (previous) {
      setConfig("baseImageSha256", previous.sha256);
      setConfig("baseImageMd5", previous.md5);
    } else {
      removeConfig("baseImageSha256");
      removeConfig("baseImageMd5");
    }
  }
  throw error;
}

const actualMd5 = readImageOutput().glanceChecksum;
if (actualMd5 !== next.md5)
  throw new Error(
    `Glance checksum mismatch: expected ${next.md5}, received ${actualMd5}`,
  );
process.stdout.write(
  `Published ${next.sha256}. Run the full Pulumi update when ready to roll the image out to VMs.\n`,
);

function pulumiOutput(args: string[]): string {
  return execFileSync("pulumi", args, {
    cwd: pulumiDirectory,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
}

function setConfig(key: string, value: string): void {
  execFileSync("pulumi", ["config", "set", key, value, "--stack", stack], {
    cwd: pulumiDirectory,
    stdio: "pipe",
  });
}

function removeConfig(key: string): void {
  execFileSync("pulumi", ["config", "rm", key, "--stack", stack], {
    cwd: pulumiDirectory,
    stdio: "pipe",
  });
}

function readConfig(): Record<string, unknown> {
  const value = JSON.parse(
    pulumiOutput(["config", "--json", "--stack", stack]),
  ) as unknown;
  if (!isRecord(value)) throw new Error("Pulumi returned invalid stack config");
  return value;
}

function configValue(config: Record<string, unknown>, key: string) {
  const entry = config[`${project}:${key}`];
  if (entry === undefined) return undefined;
  if (!isRecord(entry) || typeof entry["value"] !== "string")
    throw new Error(`Pulumi returned invalid configuration for ${key}`);
  return entry["value"];
}

function readConfiguredDigests(config: Record<string, unknown>) {
  const sha256 = configValue(config, "baseImageSha256");
  const md5 = configValue(config, "baseImageMd5");
  if (sha256 === undefined && md5 === undefined) return undefined;
  if (sha256 === undefined || md5 === undefined)
    throw new Error(
      "baseImageSha256 and baseImageMd5 must either both be set or both be absent",
    );
  return validateImageDigests(sha256, md5);
}

interface ImageOutput {
  readonly glanceChecksum: string;
  readonly sha256: string;
}

function readImageOutput(): ImageOutput {
  const value = readPulumiStackOutput(pulumiDirectory, stack, "openstackImage");
  if (
    typeof value !== "object" ||
    value === null ||
    !("sha256" in value) ||
    typeof value.sha256 !== "string" ||
    !("glanceChecksum" in value) ||
    typeof value.glanceChecksum !== "string"
  )
    throw new Error("Pulumi returned an invalid openstackImage output");
  return { glanceChecksum: value.glanceChecksum, sha256: value.sha256 };
}

function stateUsesSha256(sha256: string): boolean {
  try {
    return readImageOutput().sha256 === sha256;
  } catch {
    return false;
  }
}
