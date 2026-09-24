import { execFileSync } from "node:child_process";
import { createHash, createHmac, randomBytes } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { setEncryptedValue } from "./sops-files.ts";
import {
  validateCredentials,
  workerDatabaseUrl,
  workerProfiles,
  workerSecretPath,
  type WorkerSecretBundle,
} from "./worker-secrets.ts";
import { isWorkerLogin } from "./validation.ts";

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

function decryptedSetting(path: string, name: string) {
  try {
    const value = execFileSync(
      "sops",
      ["decrypt", "--extract", `[${JSON.stringify(name)}]`, path],
      { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] },
    ).trim();
    if (value.length === 0) throw new Error("empty setting");
    return value;
  } catch {
    throw new Error(`Unable to decrypt ${name} from ${path}`);
  }
}

function base64url(value: string) {
  return Buffer.from(value).toString("base64url");
}

function storageSubject(workerLogin: string) {
  const bytes = createHash("sha256")
    .update(`ainigma-artifact-storage:${workerLogin}`)
    .digest()
    .subarray(0, 16);
  // Stable opaque UUID used only as Storage's owner_id. Authorization uses
  // the separately signed worker_login claim and the active database lease.
  bytes[6] = (bytes[6]! & 0x0f) | 0x50;
  bytes[8] = (bytes[8]! & 0x3f) | 0x80;
  const hex = bytes.toString("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

export function artifactStorageToken(jwtSecret: string, workerLogin: string) {
  if (jwtSecret.length < 32 || !isWorkerLogin(workerLogin)) {
    throw new Error("Invalid artifact Storage token input");
  }
  const header = base64url(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const payload = base64url(
    JSON.stringify({
      iss: "supabase",
      aud: "authenticated",
      sub: storageSubject(workerLogin),
      role: "ainigma_artifact_storage_uploader",
      worker_login: workerLogin,
      // This is a host credential like its database password. It remains
      // valid until the signing key or login changes; deactivating the host
      // still makes every upload fail closed in database RLS.
      exp: 4_102_444_800,
    }),
  );
  const signature = createHmac("sha256", jwtSecret)
    .update(`${header}.${payload}`)
    .digest("base64url");
  return `${header}.${payload}.${signature}`;
}

export function syncWorkerSecretFiles(value: unknown, root: string) {
  const bundle: WorkerSecretBundle = validateCredentials(value);
  const settings = `${root}/infra/nix/supabase.${bundle.environment}.env`;
  const tenantId = setting(settings, "POOLER_TENANT_ID");
  const database = setting(settings, "POSTGRES_DB");
  const hasArtifactBuilder = bundle.credentials.some(
    (worker) => worker.profile === "artifact_builder",
  );
  const storage = hasArtifactBuilder
    ? {
        url: setting(settings, "SUPABASE_PUBLIC_URL"),
        publishableKey: setting(settings, "SUPABASE_PUBLISHABLE_KEY"),
        jwtSecret: decryptedSetting(settings, "JWT_SECRET"),
      }
    : undefined;
  const builderPepperIds = new Map<string, string>();
  for (const worker of bundle.credentials.filter((item) => item.profile === "artifact_builder")) {
    const path = workerSecretPath(root, bundle.environment, worker);
    const pepperId =
      process.env["AINIGMA_VERIFIER_PEPPER_KEY_ID"] ??
      (existsSync(path) ? decryptedSetting(path, "PEPPER_KEY_ID") : undefined);
    if (
      pepperId === undefined ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(pepperId)
    ) {
      throw new Error(
        "Set AINIGMA_VERIFIER_PEPPER_KEY_ID to an active registered verifier pepper UUID",
      );
    }
    builderPepperIds.set(worker.name, pepperId);
  }
  return bundle.credentials
    .filter((worker) => workerProfiles[worker.profile].delivery === "host")
    .map((worker) => {
      const path = workerSecretPath(root, bundle.environment, worker);
      if (worker.profile === "artifact_builder") {
        if (existsSync(path)) {
          const salt = decryptedSetting(path, "FLAG_SALT");
          if (!/^[0-9a-f]{64}$/.test(salt))
            throw new Error("Invalid persisted artifact-builder FLAG_SALT");
        } else {
          setEncryptedValue(
            root,
            path,
            "FLAG_SALT",
            randomBytes(32).toString("hex"),
            bundle.environment,
          );
        }
      }
      setEncryptedValue(
        root,
        path,
        workerProfiles[worker.profile].environmentVariable,
        workerDatabaseUrl(worker, bundle.databasePrivateIpv4, tenantId, database),
        bundle.environment,
      );
      if (worker.profile === "artifact_builder") {
        if (storage === undefined) throw new Error("Artifact Storage configuration is missing");
        setEncryptedValue(root, path, "SUPABASE_URL", storage.url, bundle.environment);
        setEncryptedValue(
          root,
          path,
          "SUPABASE_PUBLISHABLE_KEY",
          storage.publishableKey,
          bundle.environment,
        );
        setEncryptedValue(
          root,
          path,
          "AINIGMA_ARTIFACT_STORAGE_TOKEN",
          artifactStorageToken(storage.jwtSecret, worker.name),
          bundle.environment,
        );
        setEncryptedValue(
          root,
          path,
          "PEPPER_KEY_ID",
          builderPepperIds.get(worker.name)!,
          bundle.environment,
        );
      }
      return path;
    });
}
