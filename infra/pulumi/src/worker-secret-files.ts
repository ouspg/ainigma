import { readFileSync } from "node:fs";
import { setEncryptedValue } from "./sops-files.ts";
import {
  validateCredentials,
  workerDatabaseUrl,
  workerProfiles,
  workerSecretPath,
  type WorkerSecretBundle,
} from "./worker-secrets.ts";

function setting(path: string, name: string) {
  const values = readFileSync(path, "utf8")
    .split("\n")
    .filter((line) => line.startsWith(`${name}=`))
    .map((line) => line.slice(name.length + 1));
  const [value] = values;
  if (values.length !== 1 || value === undefined || value.length === 0)
    throw new Error(`${path} must contain one plaintext ${name}`);
  return value;
}

export function syncWorkerSecretFiles(value: unknown, root: string) {
  const bundle: WorkerSecretBundle = validateCredentials(value);
  const settings = `${root}/infra/nix/supabase.${bundle.environment}.env`;
  const tenantId = setting(settings, "POOLER_TENANT_ID");
  const database = setting(settings, "POSTGRES_DB");
  return bundle.credentials
    .filter((worker) => workerProfiles[worker.profile].delivery === "host")
    .map((worker) => {
      const path = workerSecretPath(root, bundle.environment, worker);
      setEncryptedValue(
        root,
        path,
        workerProfiles[worker.profile].environmentVariable,
        workerDatabaseUrl(worker, bundle.databasePrivateIpv4, tenantId, database),
      );
      return path;
    });
}
