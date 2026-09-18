import { join } from "node:path";
import * as pulumi from "@pulumi/pulumi";
import * as random from "@pulumi/random";
import { local } from "@pulumi/command";
import type { DeploymentEnvironment } from "./deployment.ts";
import { setEncryptedValue } from "./sops-files.ts";

export interface FrontBasicAuthSecret {
  readonly environment: DeploymentEnvironment;
  readonly htpasswd: string;
}

const validUsername = /^[A-Za-z0-9._-]{1,64}$/;

export function createFrontBasicAuth(
  environment: DeploymentEnvironment,
  username: string,
  passwordVersion: number,
) {
  if (!validUsername.test(username))
    throw new Error("Basic Auth username contains unsupported characters");
  if (!Number.isSafeInteger(passwordVersion) || passwordVersion < 1)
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
      triggers: [password],
      addPreviousOutputInEnv: false,
      logging: local.Logging.None,
    },
    { additionalSecretOutputs: ["stdout", "stderr"] },
  ).stdout.apply((line) => {
    const htpasswd = line.trim();
    if (!htpasswd.startsWith(`${username}:$2`))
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
  if (!value || typeof value !== "object")
    throw new Error("Missing frontBasicAuthSecret output");
  const candidate = value as Partial<FrontBasicAuthSecret>;
  if (
    (candidate.environment !== "staging" &&
      candidate.environment !== "production") ||
    typeof candidate.htpasswd !== "string" ||
    !/^[A-Za-z0-9._-]{1,64}:\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}$/.test(
      candidate.htpasswd,
    )
  )
    throw new Error("Invalid frontBasicAuthSecret output");
  return candidate as FrontBasicAuthSecret;
}

export function syncFrontBasicAuthSecret(value: unknown, root: string) {
  const secret = validateFrontBasicAuthSecret(value);
  const path = join(
    root,
    "infra/nix/secrets/front",
    `${secret.environment}.yaml`,
  );
  setEncryptedValue(root, path, "BASIC_AUTH_HTPASSWD", secret.htpasswd);
  return path;
}
