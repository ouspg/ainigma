const basicAuthUsername = /^[A-Za-z0-9._-]{1,64}$/;
const bcryptHtpasswd =
  /^[A-Za-z0-9._-]{1,64}:\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}$/;
const workerLogin = /^ainigma_[a-z][a-z0-9_]{0,54}$/;
const sha256Digest = /^[a-f0-9]{64}$/;
const md5Digest = /^[a-f0-9]{32}$/;
const supavisorTenant = /^[A-Za-z0-9_-]+$/;
const postgresDatabase = /^[A-Za-z_][A-Za-z0-9_-]*$/;

export const isBasicAuthUsername = (value: string) =>
  basicAuthUsername.test(value);

export const isBcryptHtpasswd = (value: string, username?: string) =>
  bcryptHtpasswd.test(value) &&
  (username === undefined || value.startsWith(`${username}:`));

export const isWorkerLogin = (value: string) => workerLogin.test(value);
export const isSha256Digest = (value: string) => sha256Digest.test(value);
export const isMd5Digest = (value: string) => md5Digest.test(value);
export const isSupavisorTenant = (value: string) => supavisorTenant.test(value);
export const isPostgresDatabase = (value: string) =>
  postgresDatabase.test(value);

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const isPositiveInteger = (value: unknown): value is number =>
  typeof value === "number" && Number.isSafeInteger(value) && value > 0;
