import { isIPv4 } from "node:net";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import * as pulumi from "@pulumi/pulumi";
import { local } from "@pulumi/command";

export type DeploymentStack = "staging" | "production";
export type DeploymentEnvironment = DeploymentStack;

export function deploymentStack(stack: string): DeploymentStack {
  switch (stack) {
    case "staging":
    case "production":
      return stack;
    default:
      throw new Error(
        `Unsupported deployment stack '${stack}'; use staging or production`,
      );
  }
}

export const environmentForStack = (
  stack: DeploymentStack,
): DeploymentEnvironment => stack;

export interface DeploymentInventory {
  readonly stack: DeploymentStack;
  readonly frontPublicIpv4: string;
  readonly dataPrivateIpv4: string;
  readonly workerPrivateIpv4: string;
}

export type DeploymentInventoryInputs = {
  [Key in keyof DeploymentInventory]: pulumi.Input<DeploymentInventory[Key]>;
};

export function serializeInventory(inventory: DeploymentInventory): string {
  // Select fields explicitly: structural typing permits extra properties on
  // callers' objects, but unrelated outputs must never reach the Nix store.
  const { stack, frontPublicIpv4, dataPrivateIpv4, workerPrivateIpv4 } =
    inventory;
  const schemaVersion = 1;
  const environment = environmentForStack(deploymentStack(stack));
  for (const address of [frontPublicIpv4, dataPrivateIpv4, workerPrivateIpv4]) {
    if (!isIPv4(address))
      throw new Error("Provider returned an invalid deployment IPv4 address");
  }
  return `${JSON.stringify({ schemaVersion, environment, stack, frontPublicIpv4, dataPrivateIpv4, workerPrivateIpv4 }, null, 2)}\n`;
}

export function createDeploymentInventory(
  directory: string,
  inventory: DeploymentInventoryInputs,
  options: pulumi.CustomResourceOptions = {},
) {
  const resolvedInventory = pulumi.output(inventory);
  const filename = resolvedInventory.apply(({ stack }) =>
    join(directory, `${environmentForStack(stack)}.json`),
  );
  return new local.Command(
    "deployment-inventory",
    {
      create: "node scripts/write-deployment.ts",
      update: "node scripts/write-deployment.ts",
      dir: fileURLToPath(new URL("..", import.meta.url)),
      environment: { AINIGMA_INVENTORY_PATH: filename },
      stdin: resolvedInventory.apply(serializeInventory),
      // Recreate a missing local file even when the cloud inputs are unchanged.
      // The writer avoids changing the file when its content already matches.
      triggers: [new Date().toISOString()],
      addPreviousOutputInEnv: false,
      logging: local.Logging.None,
    },
    options,
  );
}
