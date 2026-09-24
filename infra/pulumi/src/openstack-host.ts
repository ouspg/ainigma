import { isIPv4 } from "node:net";
import * as openstack from "@pulumi/openstack";
import * as pulumi from "@pulumi/pulumi";
import type { Flavor } from "./flavors.ts";

interface HostPortArgs {
  readonly name: string;
  readonly description: string;
  readonly networkId: pulumi.Input<string>;
  readonly securityGroupId: pulumi.Input<string>;
  readonly tags: string[];
}

export function createHostPort(args: HostPortArgs) {
  const port = new openstack.networking.Port(args.name, {
    name: args.name,
    description: args.description,
    networkId: args.networkId,
    adminStateUp: true,
    securityGroupIds: [args.securityGroupId],
    tags: args.tags,
  });
  const privateIpv4 = port.allFixedIps.apply((addresses) => {
    const address = addresses.find(isIPv4);
    if (address === undefined)
      throw new Error(`Port ${args.name} has no IPv4 address`);
    return address;
  });
  return { port, privateIpv4 };
}

interface HostInstanceArgs {
  readonly name: string;
  readonly flavorName: Flavor;
  readonly imageId: pulumi.Input<string>;
  readonly keyPair: pulumi.Input<string>;
  readonly portId: pulumi.Input<string>;
  readonly tags: string[];
  readonly deleteBeforeReplace?: true;
}

export function createHostInstance(args: HostInstanceArgs) {
  return new openstack.compute.Instance(
    args.name,
    {
      name: args.name,
      flavorName: args.flavorName,
      imageId: args.imageId,
      keyPair: args.keyPair,
      configDrive: true,
      networks: [{ port: args.portId }],
      stopBeforeDestroy: true,
      tags: args.tags,
    },
    args.deleteBeforeReplace ? { deleteBeforeReplace: true } : {},
  );
}
