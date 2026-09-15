import * as openstack from "@pulumi/openstack";
import * as pulumi from "@pulumi/pulumi";

interface TcpIngressArgs {
  resourceName: string;
  securityGroupId: pulumi.Input<string>;
  port: number;
  remoteIpPrefix: pulumi.Input<string>;
  description: string;
}

export function createFrontSecurityGroup(args: { sshCidr: string }) {
  const securityGroup = new openstack.networking.SecGroup("ainigma-front", {
    name: "ainigma-front",
    description: "Public ingress for the Ainigma front host",
    deleteDefaultRules: false,
    tags: ["ainigma", "front"],
  });

  addTcpIngress({
    resourceName: "ainigma-front-ssh-ipv4",
    securityGroupId: securityGroup.id,
    port: 22,
    remoteIpPrefix: args.sshCidr,
    description: "SSH administration",
  });

  for (const rule of [
    {
      resourceName: "ainigma-front-http-ipv4",
      port: 80,
      description: "HTTP for ACME and explicit API rejection",
    },
    {
      resourceName: "ainigma-front-https-ipv4",
      port: 443,
      description: "HTTPS web and Supabase API",
    },
    {
      resourceName: "ainigma-front-challenge-ipv4",
      port: 31337,
      description: "Public challenge ingress",
    },
  ]) {
    addTcpIngress({
      resourceName: rule.resourceName,
      securityGroupId: securityGroup.id,
      port: rule.port,
      remoteIpPrefix: "0.0.0.0/0",
      description: rule.description,
    });
  }

  return securityGroup;
}

export function createWorkerSecurityGroup(args: {
  frontPrivateCidr: pulumi.Input<string>;
}) {
  const securityGroup = new openstack.networking.SecGroup("ainigma-worker", {
    name: "ainigma-worker",
    description: "Private ingress for the Ainigma worker host",
    deleteDefaultRules: false,
    tags: ["ainigma", "worker"],
  });

  addTcpIngress({
    resourceName: "ainigma-worker-ssh-ipv4",
    securityGroupId: securityGroup.id,
    port: 22,
    remoteIpPrefix: args.frontPrivateCidr,
    description: "SSH through the front host",
  });
  addTcpIngress({
    resourceName: "ainigma-worker-challenge-ipv4",
    securityGroupId: securityGroup.id,
    port: 31337,
    remoteIpPrefix: args.frontPrivateCidr,
    description: "Challenge stream from the front host",
  });

  return securityGroup;
}

interface DataSecurityGroupArgs {
  frontPrivateCidr: pulumi.Input<string>;
  workerPrivateCidr: pulumi.Input<string>;
}

export function createDataSecurityGroup(args: DataSecurityGroupArgs) {
  // Keep this Pulumi resource name stable so the existing data security group
  // is tightened in place when the public data-host rules are removed.
  const securityGroup = new openstack.networking.SecGroup("ainigma-data", {
    name: "ainigma-data",
    description: "Private ingress for the Ainigma Supabase host",
    deleteDefaultRules: false,
    tags: ["ainigma", "data", "supabase"],
  });

  addTcpIngress({
    resourceName: "ainigma-data-ssh-ipv4",
    securityGroupId: securityGroup.id,
    port: 22,
    remoteIpPrefix: args.frontPrivateCidr,
    description: "SSH through the front host",
  });
  addTcpIngress({
    resourceName: "ainigma-data-supabase-api-ipv4",
    securityGroupId: securityGroup.id,
    port: 8000,
    remoteIpPrefix: args.frontPrivateCidr,
    description: "Supabase API gateway from the front host",
  });
  addTcpIngress({
    resourceName: "ainigma-data-supabase-session-ipv4",
    securityGroupId: securityGroup.id,
    port: 5432,
    remoteIpPrefix: args.workerPrivateCidr,
    description: "Supabase session pooler from the worker host",
  });
  addTcpIngress({
    resourceName: "ainigma-data-supabase-transaction-ipv4",
    securityGroupId: securityGroup.id,
    port: 6543,
    remoteIpPrefix: args.workerPrivateCidr,
    description: "Supabase transaction pooler from the worker host",
  });

  return securityGroup;
}

function addTcpIngress(args: TcpIngressArgs) {
  return new openstack.networking.SecGroupRule(args.resourceName, {
    securityGroupId: args.securityGroupId,
    direction: "ingress",
    ethertype: "IPv4",
    protocol: "tcp",
    portRangeMin: args.port,
    portRangeMax: args.port,
    remoteIpPrefix: args.remoteIpPrefix,
    description: args.description,
  });
}
