import { join } from "node:path";
import * as pulumi from "@pulumi/pulumi";
import * as random from "@pulumi/random";
import { local } from "@pulumi/command";
import type { DeploymentEnvironment } from "./deployment.ts";
import { setEncryptedValue } from "./sops-files.ts";
import {
  isBasicAuthUsername,
  isBcryptHtpasswd,
  isPositiveInteger,
  isRecord,
} from "./validation.ts";

export interface FrontBasicAuthSecret {
  readonly environment: DeploymentEnvironment;
  readonly htpasswd: string;
}

export function createFrontBasicAuth(
  environment: DeploymentEnvironment,
  username: string,
  passwordVersion: number,
) {
  if (!isBasicAuthUsername(username))
    throw new Error("Basic Auth username contains unsupported characters");
  if (!isPositiveInteger(passwordVersion))
    throw new Error("Basic Auth passwordVersion must be a positive integer");

  const password = new random.RandomPassword(
    "front-basic-auth-password",
    {
      length: 32,
      special: false,
      keepers: { passwordVersion: String(passwordVersion) },
    },
    { additionalSecretOutputs: ["result"] },
  ).result;
  const hash = new local.Command(
    "front-basic-auth-hash",
    {
      create: `htpasswd -niB ${username}`,
      update: `htpasswd -niB ${username}`,
      // -i reads one password from stdin. It never enters argv or logs.
      stdin: pulumi.interpolate`${password}\n`,
      addPreviousOutputInEnv: false,
      logging: local.Logging.None,
    },
    { additionalSecretOutputs: ["stdout", "stderr"] },
  ).stdout.apply((line) => {
    const htpasswd = line.trim();
    if (!isBcryptHtpasswd(htpasswd, username))
      throw new Error("htpasswd did not produce a bcrypt entry");
    return htpasswd;
  });

  return {
    password: pulumi.secret(password),
    secret: pulumi.secret(pulumi.all({ environment, htpasswd: hash })),
  };
}

export function validateFrontBasicAuthSecret(
  value: unknown,
): FrontBasicAuthSecret {
  if (!isRecord(value)) throw new Error("Missing frontBasicAuthSecret output");
  if (
    (value["environment"] !== "staging" &&
      value["environment"] !== "production") ||
    typeof value["htpasswd"] !== "string" ||
    !isBcryptHtpasswd(value["htpasswd"])
  )
    throw new Error("Invalid frontBasicAuthSecret output");
  return {
    environment: value["environment"],
    htpasswd: value["htpasswd"],
  };
}

export function syncFrontBasicAuthSecret(value: unknown, root: string) {
  const secret = validateFrontBasicAuthSecret(value);
  const path = join(
    root,
    "infra/nix/secrets/front",
    `${secret.environment}.yaml`,
  );
  setEncryptedValue(
    root,
    path,
    "BASIC_AUTH_HTPASSWD",
    secret.htpasswd,
    secret.environment,
  );
  return path;
}
