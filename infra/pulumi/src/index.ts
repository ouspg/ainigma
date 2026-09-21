// Main program for the `ainigma-infrastructure` Pulumi project. Run it through
// `pulumi preview`/`pulumi up` from infra/pulumi; do not execute this file with
// Node. It provisions OpenStack resources and writes the typed Nix inventory.
import { resolve } from "node:path";

import * as openstack from "@pulumi/openstack";
import * as pulumi from "@pulumi/pulumi";

import { resolveChallengeIngressGates } from "./challenge-ingress.ts";
import { createDataVolume } from "./data-volume.ts";
import {
  createDataSecurityGroup,
  createFrontSecurityGroup,
  createWorkerSecurityGroup,
} from "./security-groups.ts";
import { createNixosImage, validateImageDigests } from "./image.ts";
import { createDeploymentInventory, deploymentStack } from "./deployment.ts";

import {
  configuredFlavor,
  validateVmBudget,
  type HostFlavors,
} from "./flavors.ts";
import { createFrontBasicAuth } from "./front-secrets.ts";
import { createHostInstance, createHostPort } from "./openstack-host.ts";
import {
  infrastructureDirectory,
  resolveBaseImagePath,
} from "./project-paths.ts";

const scope = openstack.identity.getAuthScopeOutput({
  name: "current",
  setTokenId: false,
});
const config = new pulumi.Config();
// Reject unmapped stacks before reading images or declaring cloud resources.
const stack = deploymentStack(pulumi.getStack());
const frontBasicAuth = createFrontBasicAuth(
  stack,
  config.require("frontBasicAuthUsername"),
  config.requireNumber("frontBasicAuthPasswordVersion"),
);

const imagePath = resolveBaseImagePath(config.get("baseImagePath"));

const {
  image,
  sha256: imageSha256,
  sizeBytes: imageSize,
  glanceChecksum,
} = createNixosImage(
  imagePath,
  validateImageDigests(
    config.require("baseImageSha256"),
    config.require("baseImageMd5"),
  ),
);

const keyPairName = "ainigma-main";
const publicNetworkName = config.get("publicNetworkName") ?? "public";
const privateNetworkName = config.get("networkName");
const sshCidr = config.get("sshCidr") ?? "0.0.0.0/0";
const dataVolumeSizeGb = config.requireNumber("dataVolumeSizeGb");
const challengeIngress = resolveChallengeIngressGates(
  config.getBoolean("challengeIngressEnabled") ?? false,
  config.getBoolean("challengeWorkerIngressEnabled"),
);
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
const frontSecurityGroup = createFrontSecurityGroup({
  sshCidr,
  publicChallengeIngressEnabled: challengeIngress.publicEnabled,
});
const { port: frontPort, privateIpv4: frontPrivateIpv4 } = createHostPort({
  name: "ainigma-front",
  description: "Primary port for the Ainigma front host",
  networkId: privateNetwork.id,
  securityGroupId: frontSecurityGroup.id,
  tags: ["ainigma", "front"],
});
const frontPrivateCidr = frontPrivateIpv4.apply((address) => `${address}/32`);

const workerSecurityGroup = createWorkerSecurityGroup({
  frontPrivateCidr,
  workerChallengeIngressEnabled: challengeIngress.workerEnabled,
});
const { port: workerPort, privateIpv4: workerPrivateIpv4 } = createHostPort({
  name: "ainigma-worker",
  description: "Primary port for the Ainigma worker host",
  networkId: privateNetwork.id,
  securityGroupId: workerSecurityGroup.id,
  tags: ["ainigma", "worker"],
});
const workerPrivateCidr = workerPrivateIpv4.apply((address) => `${address}/32`);

// Preserve the existing data resource identity. Its old public rules are
// replaced with private front/worker rules, avoiding a needless data-host
// security-group replacement.
const dataSecurityGroup = createDataSecurityGroup({
  frontPrivateCidr,
  workerPrivateCidr,
});
const { port: dataPort, privateIpv4: dataPrivateIpv4 } = createHostPort({
  name: "ainigma-data",
  description: "Primary port for the Ainigma Supabase host",
  networkId: privateNetwork.id,
  securityGroupId: dataSecurityGroup.id,
  tags: ["ainigma", "data", "supabase"],
});

const frontServer = createHostInstance({
  name: "ainigma-front",
  flavorName: flavors.front,
  imageId: image.id,
  keyPair: verifiedKeyPairName,
  portId: frontPort.id,
  tags: ["ainigma", "front"],
});

const workerServer = createHostInstance({
  name: "ainigma-worker",
  flavorName: flavors.worker,
  imageId: image.id,
  keyPair: verifiedKeyPairName,
  portId: workerPort.id,
  tags: ["ainigma", "worker"],
});

// Keep the existing data-server Pulumi identity so the boot VM and its
// protected volume are updated in place. It no longer receives a floating IP.
const dataServerInstance = createHostInstance({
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
    dataPrivateIpv4,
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
  () => `infra/nix/deployments/${stack}.json`,
);
export const databasePrivateIpv4 = dataPrivateIpv4;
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
  glanceChecksum,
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
  fixedIpv4: dataPrivateIpv4,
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

function sshKeyMaterial(publicKey: string): string {
  return publicKey.trim().split(/\s+/, 2).join(" ");
}
