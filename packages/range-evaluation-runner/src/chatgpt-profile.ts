import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { constants } from "node:fs";
import { lstat, open, rename, rm, unlink } from "node:fs/promises";
import { createServer } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import type { components } from "@ainigma/range-client";
import { z } from "zod";
import {
  clientIdSchema,
  credentialClientIdSchema,
  credentialsSchema,
  exchange,
  hostIdSchema,
  isCodexClientId,
  parseCodexAuth,
  PlanDisabled,
  Reauthorize,
  renew,
  revoke,
  subjectSchema,
  type begin,
} from "./chatgpt-oauth.ts";
import { chatgptVault, maxProfileBytes, UnconfirmedVaultWrite } from "./chatgpt-vault.ts";
import { SignInRequired } from "./chatgpt.ts";

// One personal installation. Keep registration through logout, but remove every
// token. A subsequent login may only reconnect the same client and subject.
const registration = z
  .strictObject({
    hostId: hostIdSchema,
    clientId: credentialClientIdSchema.optional(),
    subject: subjectSchema.optional(),
    credentials: credentialsSchema.optional(),
    consentRequired: z.literal(true).optional(),
  })
  .refine(
    (value) =>
      (!value.subject || value.clientId !== undefined) &&
      (!value.consentRequired || (value.subject !== undefined && !value.credentials)) &&
      (!value.credentials ||
        (value.credentials.clientId === value.clientId &&
          value.credentials.subject === value.subject)),
  );
type Profile = z.infer<typeof registration>;

// The temporary API snapshot contains published catalog metadata only.
export async function savePrivate(path: string, value: components["schemas"]["Catalog"]) {
  const temp = path + "." + randomUUID();
  const file = await open(temp, "wx", 0o600);
  try {
    try {
      await file.writeFile(JSON.stringify(value));
      await file.sync();
    } finally {
      await file.close();
    }
    await rename(temp, path);
  } finally {
    await rm(temp, { force: true });
  }
}

function missing(error: NodeJS.ErrnoException) {
  if (error.code !== "ENOENT") throw error;
}

// Older installations kept one registration per Unix account, without an
// operator or database binding. Never use that file as a runtime credential.
async function legacyProfile(owner: string) {
  const dir = join(homedir(), ".local/state/ainigma/chatgpt");
  const directory = await lstat(dir).catch(missing);
  if (!directory) return undefined;
  if (
    !directory.isDirectory() ||
    directory.uid !== process.getuid!() ||
    (directory.mode & 0o077) !== 0
  )
    throw new Error("Unsafe profile directory");
  const path = join(dir, "connection.json");
  const file = await open(
    path,
    constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK,
  ).catch(missing);
  if (!file) return undefined;
  try {
    const stat = await file.stat();
    if (
      !stat.isFile() ||
      stat.nlink !== 1 ||
      stat.uid !== process.getuid!() ||
      (stat.mode & 0o077) !== 0 ||
      stat.size > maxProfileBytes
    )
      throw new Error("Unsafe local profile");
    // Bound the read even if the file changes between stat and read.
    const bytes = Buffer.alloc(stat.size + 1);
    const { bytesRead } = await file.read(bytes);
    if (bytesRead !== stat.size) throw new Error("Legacy ChatGPT profile changed during import");
    const raw = new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(0, bytesRead));
    const profile = registration.parse(JSON.parse(raw));
    // Only the exact host-only seed emitted by the former writer may move
    // without confirmation. Duplicate JSON fields can conceal other data.
    const seed = JSON.stringify({ hostId: profile.hostId });
    if (raw !== seed && process.env["RANGE_CHATGPT_MIGRATE_OWNER"] !== owner)
      throw new Error("Legacy ChatGPT profile import requires owner confirmation");
    return {
      raw,
      async remove() {
        const current = await lstat(path);
        if (
          current.dev !== stat.dev ||
          current.ino !== stat.ino ||
          current.ctimeMs !== stat.ctimeMs
        )
          throw new Error("Legacy ChatGPT profile changed during import");
        await unlink(path);
      },
    };
  } finally {
    await file.close();
  }
}

async function load(signal?: AbortSignal) {
  const vault = chatgptVault();
  const legacy = await legacyProfile(vault.owner);
  let raw = await vault.read(signal);
  if (raw === null) {
    raw = legacy?.raw ?? JSON.stringify({ hostId: "urn:uuid:" + randomUUID() });
    await vault.write(null, raw);
  }
  if (legacy) {
    // A previous import may have committed before the process stopped. Only
    // remove the original after a fresh read confirms the exact same bytes.
    if (legacy.raw !== raw || (await vault.read(signal)) !== legacy.raw)
      throw new Error("Legacy ChatGPT profile conflicts with Vault");
    await legacy.remove();
  }
  const profile = registration.parse(JSON.parse(raw));
  async function save() {
    const next = JSON.stringify(registration.parse(profile));
    await vault.write(raw, next).catch(async (error: unknown) => {
      if (!(error instanceof UnconfirmedVaultWrite)) throw error;
      // The OAuth exchange may have consumed the old token. Reconcile only
      // the Vault commit, without repeating the exchange or replacing a peer.
      const current = await vault.read();
      if (current === next) return;
      if (current !== raw) throw error;
      await vault.write(raw, next);
    });
    raw = next;
  }
  return { profile, save };
}

// Linux abstract sockets vanish on process exit. Only one local writer can
// exchange a rotating refresh token, including across simultaneous runner jobs.
async function locked<T>(
  signal: AbortSignal | undefined,
  operation: (profile: Profile, save: () => Promise<void>) => Promise<T>,
) {
  const lock = createServer((socket) => socket.destroy());
  try {
    // Another harness or the catalog may be refreshing this same account.
    // Wait briefly, then read the updated profile under the same lock.
    for (let attempt = 0; ; attempt++) {
      signal?.throwIfAborted();
      try {
        lock.listen("\0ainigma-plan-" + process.getuid!());
        await once(lock, "listening");
        break;
      } catch (error) {
        if (
          !(error instanceof Error && "code" in error && error.code === "EADDRINUSE") ||
          attempt >= 50
        )
          throw error;
        await sleep(100, undefined, { signal });
      }
    }
    signal?.throwIfAborted();
    const { profile, save } = await load(signal);
    signal?.throwIfAborted();
    return await operation(profile, save);
  } catch (error) {
    if (error instanceof SignInRequired || error instanceof PlanDisabled) throw error;
    throw new Error("ChatGPT profile unavailable");
  } finally {
    if (lock.listening) await new Promise<void>((resolve) => lock.close(() => resolve()));
  }
}

export function installation() {
  return locked(undefined, async ({ hostId, clientId, consentRequired }) => ({
    hostId,
    clientId: clientId && !isCodexClientId(clientId) ? clientId : undefined,
    consentRequired,
  }));
}

export function authorize(
  client: string,
  redirect: string,
  code: string,
  pending: ReturnType<typeof begin>,
  signal: AbortSignal,
) {
  return locked(signal, async (profile, save) => {
    const clientId = clientIdSchema.parse(client);
    const replacesCodex = profile.clientId !== undefined && isCodexClientId(profile.clientId);
    if (
      new URL(pending.url).searchParams.get("ext_agent_host_id") !== profile.hostId ||
      (profile.clientId && profile.clientId !== clientId && !replacesCodex)
    )
      throw new Error("Registration mismatch");
    if (!profile.clientId) {
      profile.clientId = clientId;
      await save();
    }
    const result = await exchange(clientId, redirect, code, pending, signal).catch(
      async (error: unknown) => {
        if (
          error instanceof PlanDisabled &&
          (replacesCodex || !profile.subject || profile.subject === error.subject)
        ) {
          if (replacesCodex) profile.clientId = clientId;
          profile.subject = error.subject;
          profile.consentRequired = true;
          delete profile.credentials;
          await save();
          return undefined;
        }
        throw error;
      },
    );
    if (!result) return "disabled";
    if (replacesCodex) {
      profile.clientId = clientId;
      delete profile.subject;
      delete profile.consentRequired;
    }
    if (profile.subject && profile.subject !== result.subject) throw new Error("Account mismatch");
    const welcome = profile.subject === undefined || profile.consentRequired;
    delete profile.consentRequired;
    profile.subject = result.subject;
    profile.credentials = result;
    await save();
    return welcome ? "welcome" : "connected";
  });
}

export async function importCodex(raw: string, signal: AbortSignal) {
  // Validate signed tokens before taking the profile lock; JWKS access is a
  // network operation and must not block another refresh of a rotating grant.
  const credentials = await parseCodexAuth(raw, signal);
  return locked(signal, async (profile, save) => {
    profile.clientId = credentials.clientId;
    profile.subject = credentials.subject;
    delete profile.consentRequired;
    profile.credentials = credentials;
    await save();
    return "connected";
  });
}

export function accessToken(signal: AbortSignal) {
  return locked(signal, async (profile, save) => {
    signal.throwIfAborted();
    if (profile.consentRequired) throw new PlanDisabled(profile.subject!);
    if (!profile.credentials) throw new SignInRequired();
    if (profile.credentials.expiresAt <= Date.now() + 120_000) {
      try {
        profile.credentials = await renew(profile.credentials, signal);
      } catch (error) {
        if (!(error instanceof Reauthorize)) throw error;
        delete profile.credentials;
        if (error instanceof PlanDisabled) profile.consentRequired = true;
        await save();
        if (error instanceof PlanDisabled) throw error;
        throw new SignInRequired();
      }
      await save();
      signal.throwIfAborted();
    }
    return profile.credentials.accessToken;
  });
}

export function disconnect(signal: AbortSignal) {
  return locked(signal, async (profile, save) => {
    if (!profile.credentials) return true;
    const imported = isCodexClientId(profile.credentials.clientId);
    const confirmed = await revoke(profile.credentials, signal).then(
      () => true,
      () => false,
    );
    delete profile.credentials;
    if (imported) {
      delete profile.clientId;
      delete profile.subject;
    }
    await save();
    return confirmed;
  });
}
