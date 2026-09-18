// Main program for the `ainigma-infrastructure` Pulumi project. Run it through
// `pulumi preview`/`pulumi up` from infra/pulumi; do not execute this file with
// Node. It provisions OpenStack resources and writes the typed Nix inventory.
import { dirname, resolve } from "node:path";
import { isIPv4 } from "node:net";
import { fileURLToPath } from "node:url";

import * as openstack from "@pulumi/openstack";
import * as pulumi from "@pulumi/pulumi";

import { createDataVolume } from "./data-volume.ts";
import {
  createDataSecurityGroup,
  createFrontSecurityGroup,
  createWorkerSecurityGroup,
} from "./security-groups.ts";
import { createNixosImage } from "./image.ts";
import {
  createDeploymentInventory,
  deploymentStack,
  environmentForStack,
} from "./deployment.ts";

import {
  configuredFlavor,
  validateVmBudget,
  type HostFlavors,
} from "./flavors.ts";
import { createFrontBasicAuth } from "./front-secrets.ts";

const scope = openstack.identity.getAuthScopeOutput({
  name: "current",
  setTokenId: false,
});
const config = new pulumi.Config();
// Reject unmapped stacks before reading images or declaring cloud resources.
const stack = deploymentStack(pulumi.getStack());
const deploymentEnvironment = environmentForStack(stack);
const frontBasicAuth = createFrontBasicAuth(
  deploymentEnvironment,
  config.require("frontBasicAuthUsername"),
  config.requireNumber("frontBasicAuthPasswordVersion"),
);

const infrastructureDirectory = resolve(
  dirname(fileURLToPath(import.meta.url)),
  "../..",
);
const imagePath = resolve(
  infrastructureDirectory,
  config.get("baseImagePath") ?? "nix/result/ainigma-nixos-csc-pouta.qcow2",
);

const {
  image,
  sha256: imageSha256,
  sizeBytes: imageSize,
} = await createNixosImage(imagePath);

const keyPairName = "ainigma-main";
const publicNetworkName = config.get("publicNetworkName") ?? "public";
const privateNetworkName = config.get("networkName");
const sshCidr = config.get("sshCidr") ?? "0.0.0.0/0";
const dataVolumeSizeGb = config.requireNumber("dataVolumeSizeGb");
if (!Number.isSafeInteger(dataVolumeSizeGb) || dataVolumeSizeGb < 1) {
  throw new Error("dataVolumeSizeGb must be a positive integer");
}

const flavors: HostFlavors = {
  front: configuredFlavor(config.get("frontFlavor") ?? "standard.small"),
  worker: configuredFlavor(config.get("workerFlavor") ?? "standard.small"),
  supabase: configuredFlavor(config.get("supabaseFlavor") ?? "standard.large"),
};
const vmBudget = validateVmBudget(flavors);

const expectedSshPublicKey =
  "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDO/2G0mCCGzuDPWc7CJ2HrgxRXZp9Cm6FSUAI7GH3xVGDfI0GvvkIVXC3jLfW+/uj8dPaDryqRuRojEWdnkzouxceT2WwL3ozKZXo6N4Ofrtad9LuTKgyT2E1tGt7Ri5fRQ2VcsF8t5h4e578+NNlfygjP9XY2JMtu9RcGyf9FDcED7O3Om6Is1Kt5ROLHMyoLGLjM7c+QxUtFr99cYfnkFeMZR5VAGWbaX8GKDFPcd6mEz3LsLBToHhfWH7JFMTXYjc9RRfv7wR/KDxtD2n3XA1hEp8R37rCXxQYbTY+n5XjWwRiUp4y01Mu/Itp1enbHckryWR8JlI2VXVprpNLL";

const privateNetwork = openstack.networking.getNetworkOutput(
  privateNetworkName
    ? { name: privateNetworkName, external: false }
    : { tenantId: scope.projectId, external: false },
);
openstack.networking.getNetworkOutput({
  name: publicNetworkName,
  external: true,
});

const keyPair = openstack.compute.getKeypairOutput({ name: keyPairName });
const verifiedKeyPairName = keyPair.publicKey.apply((publicKey) => {
  if (sshKeyMaterial(publicKey) !== sshKeyMaterial(expectedSshPublicKey)) {
    throw new Error(
      `OpenStack key pair ${keyPairName} does not match the expected public key`,
    );
  }
  return keyPairName;
});

// The front host is the only public VM. The worker and Supabase hosts use
// private addresses and receive rules only from the front/worker ports.
const frontSecurityGroup = createFrontSecurityGroup({ sshCidr });
const frontPort = createPort({
  resourceName: "ainigma-front",
  name: "ainigma-front",
  description: "Primary port for the Ainigma front host",
  networkId: privateNetwork.id,
  securityGroupId: frontSecurityGroup.id,
  tags: ["ainigma", "front"],
});
const frontPrivateIpv4 = firstPrivateIpv4(frontPort);
const frontPrivateCidr = frontPrivateIpv4.apply((address) => `${address}/32`);

const workerSecurityGroup = createWorkerSecurityGroup({ frontPrivateCidr });
const workerPort = createPort({
  resourceName: "ainigma-worker",
  name: "ainigma-worker",
  description: "Primary port for the Ainigma worker host",
  networkId: privateNetwork.id,
  securityGroupId: workerSecurityGroup.id,
  tags: ["ainigma", "worker"],
});
const workerPrivateIpv4 = firstPrivateIpv4(workerPort);
const workerPrivateCidr = workerPrivateIpv4.apply((address) => `${address}/32`);

// Preserve the existing data resource identity. Its old public rules are
// replaced with private front/worker rules, avoiding a needless data-host
// security-group replacement.
const dataSecurityGroup = createDataSecurityGroup({
  frontPrivateCidr,
  workerPrivateCidr,
});
const dataPort = createPort({
  resourceName: "ainigma-data",
  name: "ainigma-data",
  description: "Primary port for the Ainigma Supabase host",
  networkId: privateNetwork.id,
  securityGroupId: dataSecurityGroup.id,
  tags: ["ainigma", "data", "supabase"],
});

const frontServer = createServer({
  resourceName: "ainigma-front",
  name: "ainigma-front",
  flavorName: flavors.front,
  imageId: image.id,
  keyPair: verifiedKeyPairName,
  portId: frontPort.id,
  tags: ["ainigma", "front"],
});

const workerServer = createServer({
  resourceName: "ainigma-worker",
  name: "ainigma-worker",
  flavorName: flavors.worker,
  imageId: image.id,
  keyPair: verifiedKeyPairName,
  portId: workerPort.id,
  tags: ["ainigma", "worker"],
});

// Keep the existing data-server Pulumi identity so the boot VM and its
// protected volume are updated in place. It no longer receives a floating IP.
const dataServerInstance = createServer({
  resourceName: "ainigma-data",
  name: "ainigma-data",
  flavorName: flavors.supabase,
  imageId: image.id,
  keyPair: verifiedKeyPairName,
  portId: dataPort.id,
  tags: ["ainigma", "data", "supabase"],
});

const { attachment: dataVolumeAttachment, volume: dataVolume } =
  createDataVolume({
    instanceId: dataServerInstance.id,
    sizeGb: dataVolumeSizeGb,
  });

// Keep the existing Pulumi resource identity so the allocated address is
// reassociated with the front port instead of being released and reallocated.
const floatingIp = new openstack.networking.FloatingIp("ainigma-data", {
  pool: publicNetworkName,
  portId: frontPort.id,
  description: "Public address for the Ainigma front host",
  tags: ["ainigma", "front"],
});

const inventory = createDeploymentInventory(
  resolve(infrastructureDirectory, "nix/deployments"),
  {
    stack,
    frontPublicIpv4: floatingIp.address,
    dataPrivateIpv4: firstPrivateIpv4(dataPort),
    workerPrivateIpv4,
  },
  {
    dependsOn: [
      frontServer,
      workerServer,
      dataServerInstance,
      dataVolumeAttachment,
    ],
  },
);
export const deploymentInventoryPath = inventory.id.apply(
  () => `infra/nix/deployments/${deploymentEnvironment}.json`,
);
export const databasePrivateIpv4 = firstPrivateIpv4(dataPort);
export const frontBasicAuthPassword = frontBasicAuth.password;
export const frontBasicAuthSecret = frontBasicAuth.secret;

export const project = {
  id: scope.projectId,
  name: scope.projectName,
};

export const user = {
  id: scope.userId,
  name: scope.userName,
};

export const region = scope.region;
export const vmResources = vmBudget;
export const openstackImage = {
  id: image.id,
  name: image.name,
  path: imagePath,
  sha256: imageSha256,
  glanceChecksum: image.checksum,
  sizeBytes: imageSize,
};

export const frontServerOutput = {
  id: frontServer.id,
  name: frontServer.name,
  fixedIpv4: frontPrivateIpv4,
  floatingIpv4: floatingIp.address,
  flavor: flavors.front,
  keyPair: keyPair.name,
  keyFingerprint: keyPair.fingerprint,
  network: privateNetwork.name,
  securityGroup: frontSecurityGroup.name,
};

export const workerServerOutput = {
  id: workerServer.id,
  name: workerServer.name,
  fixedIpv4: workerPrivateIpv4,
  flavor: flavors.worker,
  keyPair: keyPair.name,
  keyFingerprint: keyPair.fingerprint,
  network: privateNetwork.name,
  securityGroup: workerSecurityGroup.name,
};

const supabaseOutput = {
  id: dataServerInstance.id,
  name: dataServerInstance.name,
  fixedIpv4: firstPrivateIpv4(dataPort),
  flavor: flavors.supabase,
  keyPair: keyPair.name,
  keyFingerprint: keyPair.fingerprint,
  network: privateNetwork.name,
  securityGroup: dataSecurityGroup.name,
  dataVolume: {
    id: dataVolume.id,
    name: dataVolume.name,
    sizeGb: dataVolume.size,
    device: dataVolumeAttachment.device,
  },
};

// Keep dataServer as a compatibility alias for existing deployment scripts.
export const supabaseServer = supabaseOutput;
export const dataServer = supabaseOutput;

function createPort(args: {
  resourceName: string;
  name: string;
  description: string;
  networkId: pulumi.Input<string>;
  securityGroupId: pulumi.Input<string>;
  tags: string[];
}) {
  return new openstack.networking.Port(args.resourceName, {
    name: args.name,
    description: args.description,
    networkId: args.networkId,
    adminStateUp: true,
    securityGroupIds: [args.securityGroupId],
    tags: args.tags,
  });
}

function createServer(args: {
  resourceName: string;
  name: string;
  flavorName: string;
  imageId: pulumi.Input<string>;
  keyPair: pulumi.Input<string>;
  portId: pulumi.Input<string>;
  tags: string[];
}) {
  return new openstack.compute.Instance(args.resourceName, {
    name: args.name,
    flavorName: args.flavorName,
    imageId: args.imageId,
    keyPair: args.keyPair,
    configDrive: true,
    networks: [{ port: args.portId }],
    stopBeforeDestroy: true,
    tags: args.tags,
  });
}

function firstPrivateIpv4(port: openstack.networking.Port) {
  return port.allFixedIps.apply((addresses) => {
    const address = addresses.find(isIPv4);
    if (address === undefined) {
      throw new Error(`Port ${port.name} has no IPv4 address`);
    }
    return address;
  });
}

function sshKeyMaterial(publicKey: string): string {
  return publicKey.trim().split(/\s+/, 2).join(" ");
}
