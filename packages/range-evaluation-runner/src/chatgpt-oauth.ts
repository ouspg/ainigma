import { createHash, randomBytes } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { createLocalJWKSet, decodeJwt, jwtVerify } from "jose";
import { z } from "zod";

// Pinned to https://auth.openai.com/.well-known/openid-configuration. Never
// follow callback- or token-supplied URLs to exchange secrets or resolve keys.
export const agentName = "Ainigma Range";
const issuer = "https://auth.openai.com";
const resource = "https://api.openai.com/v1";
const registration = "dynamic_agent_client";
const planScopes = ["offline_access", "resource.invoke", "chatgpt.tokens.use.direct"];
const requestedScopes = ["openid", "profile", "email", ...planScopes].join(" ");

export const hostIdSchema = z
  .string()
  .startsWith("urn:uuid:")
  .refine((id) => z.uuidv4().safeParse(id.slice("urn:uuid:".length)).success);
export const clientIdSchema = z
  .string()
  .max(256)
  .regex(/^oaiapp_[A-Za-z0-9_-]+$/);
const codexClientIdSchema = z
  .string()
  .max(256)
  .regex(/^app_[A-Za-z0-9_-]+$/);
export const credentialClientIdSchema = z.union([clientIdSchema, codexClientIdSchema]);
const codexAuthBytes = 12 * 1024;
export const isCodexClientId = (clientId: string) =>
  codexClientIdSchema.safeParse(clientId).success;
const opaque = z.string().regex(/^[\x21-\x7e]+$/);
export const subjectSchema = opaque.max(255);
const authorizationCode = opaque.max(8192);
const accessToken = z
  .string()
  .max(32_768)
  .regex(/^[\w.~/+-]+=*$/);
const refreshToken = opaque.max(32_768);
const idToken = z
  .string()
  .max(32_768)
  .regex(/^[\w-]+\.[\w-]+\.[\w-]+$/);
// RFC 6749 scope-token excludes spaces, double quotes and backslashes.
const scopes = z
  .array(
    z
      .string()
      .max(128)
      .regex(/^[\x21\x23-\x5b\x5d-\x7e]+$/),
  )
  .max(64);
const allowsPlan = (values: string[]) => planScopes.every((scope) => values.includes(scope));

export const credentialsSchema = z
  .strictObject({
    clientId: credentialClientIdSchema,
    subject: subjectSchema,
    accessToken,
    refreshToken,
    idToken,
    expiresAt: z.int().positive(),
    scopes,
  })
  .refine(
    (value) =>
      clientIdSchema.safeParse(value.clientId).success
        ? allowsPlan(value.scopes)
        : value.scopes.includes("offline_access"),
    "Missing ChatGPT permissions",
  );
export type Credentials = z.output<typeof credentialsSchema>;

// Only confirmed terminal errors permit the caller to discard a saved session.
export class Reauthorize extends Error {}

export class InvalidCodexAuth extends Error {}

export class PlanDisabled extends Reauthorize {
  readonly subject: string;
  constructor(subject: string) {
    super("ChatGPT plan usage was not granted");
    this.subject = subject;
  }
}

export function begin(
  hostId: string,
  redirectUri: string,
  clientId?: string,
  requestConsent = false,
) {
  if (
    !hostIdSchema.safeParse(hostId).success ||
    (clientId !== undefined && !clientIdSchema.safeParse(clientId).success) ||
    !/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/auth\/callback$/.test(redirectUri) ||
    !URL.canParse(redirectUri)
  )
    throw new Error("Invalid ChatGPT sign-in parameters");
  const state = randomBytes(32).toString("base64url");
  const nonce = randomBytes(32).toString("base64url");
  const verifier = randomBytes(64).toString("base64url");
  const query = new URLSearchParams({
    client_id: clientId ?? registration,
    ext_agent_host_id: hostId,
    response_type: "code",
    redirect_uri: redirectUri,
    scope: requestedScopes,
    resource,
    state,
    nonce,
    code_challenge_method: "S256",
    code_challenge: createHash("sha256").update(verifier).digest("base64url"),
  });
  if (!clientId) query.set("agent_name_hint", agentName);
  else if (requestConsent) query.set("prompt", "consent");
  return { url: `${issuer}/api/accounts/authorize?${query}`, state, nonce, verifier };
}

type RequestBody = { form: Record<string, string> } | { json: unknown };

async function request(
  path:
    | "/api/accounts/oauth/token"
    | "/api/accounts/oauth/revoke"
    | "/oauth/token"
    | "/oauth/revoke"
    | "/.well-known/jwks.json",
  parent: AbortSignal,
  body?: RequestBody,
) {
  const signal = AbortSignal.any([parent, AbortSignal.timeout(10_000)]);
  try {
    signal.throwIfAborted();
    const response = await fetch(issuer + path, {
      ...(body && {
        method: "POST",
        body: "form" in body ? new URLSearchParams(body.form) : JSON.stringify(body.json),
      }),
      headers: {
        Accept: "application/json",
        ...(body && "json" in body && { "Content-Type": "application/json" }),
      },
      redirect: "error",
      cache: "no-store",
      credentials: "omit",
      signal,
    });
    const chunks: Uint8Array[] = [];
    let bytes = 0;
    await response.body?.pipeTo(
      new WritableStream<Uint8Array>({
        write(chunk) {
          bytes += chunk.byteLength;
          if (bytes > 128 * 1024) throw new Error("Oversized OAuth response");
          chunks.push(chunk);
        },
      }),
      { signal },
    );
    return {
      status: response.status,
      body: new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(chunks)),
    };
  } catch {
    throw new Error(
      signal.aborted
        ? "ChatGPT authorization cancelled or timed out"
        : "ChatGPT authorization request failed",
    );
  }
}

async function signingKeys(signal: AbortSignal) {
  const jwks = await request("/.well-known/jwks.json", signal);
  if (jwks.status !== 200) throw new Error("ChatGPT signing keys unavailable");
  try {
    return createLocalJWKSet(JSON.parse(jwks.body));
  } catch {
    throw new Error("ChatGPT signing keys unavailable");
  }
}

// Imported credentials may have short-lived tokens that expired while the
// refresh token remains renewable. Verify the signature inside the token's
// signed lifetime, then enforce the normal current-time rules separately.
function signedDate(token: string) {
  const { iat, exp } = decodeJwt(token);
  if (
    typeof iat !== "number" ||
    typeof exp !== "number" ||
    !Number.isSafeInteger(iat) ||
    !Number.isSafeInteger(exp) ||
    exp <= iat
  )
    throw new Error("Invalid signed token lifetime");
  return new Date(Math.floor((iat + exp) / 2) * 1000);
}

async function verifyIdentity(
  token: string,
  clientId: string,
  nonce: string | undefined,
  signal: AbortSignal,
  keys?: ReturnType<typeof createLocalJWKSet>,
  allowExpired = false,
) {
  const keySet = keys ?? (await signingKeys(signal));
  try {
    const currentDate = allowExpired ? signedDate(token) : undefined;
    const { payload, protectedHeader } = await jwtVerify(token, keySet, {
      algorithms: ["RS256"],
      issuer,
      audience: clientId,
      requiredClaims: ["sub", "exp", "iat"],
      ...(currentDate && { currentDate }),
    });
    if (
      !protectedHeader.kid?.trim() ||
      (nonce !== undefined && payload["nonce"] !== nonce) ||
      ((payload["azp"] !== undefined || (Array.isArray(payload.aud) && payload.aud.length > 1)) &&
        payload["azp"] !== clientId) ||
      !payload.iat ||
      !Number.isSafeInteger(payload.iat) ||
      payload.iat > Date.now() / 1000 + 5 ||
      !payload.exp ||
      !Number.isSafeInteger(payload.exp) ||
      payload.exp <= payload.iat
    )
      throw new Error("Invalid ID token claims");
    return subjectSchema.parse(payload.sub);
  } catch {
    // JOSE errors can carry the full claims. Never forward them to the host.
    throw new Error("Invalid ChatGPT identity token");
  }
}

function scopeClaims(payload: Record<string, unknown>) {
  if (typeof payload["scope"] === "string") return scopes.parse(payload["scope"].split(" "));
  if (Array.isArray(payload["scp"])) return scopes.parse(payload["scp"]);
  throw new Error("Missing ChatGPT scopes");
}

async function verifyAccessToken(
  token: string,
  clientId: string,
  keys: ReturnType<typeof createLocalJWKSet>,
  allowExpired: boolean,
) {
  try {
    const currentDate = allowExpired ? signedDate(token) : undefined;
    const { payload, protectedHeader } = await jwtVerify(token, keys, {
      algorithms: ["RS256"],
      issuer,
      audience: resource,
      requiredClaims: ["sub", "exp", "iat", "client_id"],
      ...(currentDate && { currentDate }),
    });
    if (
      !protectedHeader.kid?.trim() ||
      payload["client_id"] !== clientId ||
      !payload.iat ||
      !Number.isSafeInteger(payload.iat) ||
      payload.iat > Date.now() / 1000 + 5 ||
      !payload.exp ||
      !Number.isSafeInteger(payload.exp) ||
      payload.exp <= payload.iat
    )
      throw new Error("Invalid access token claims");
    const auth = z
      .looseObject({ chatgpt_account_id: opaque.max(255).optional() })
      .safeParse(payload["https://api.openai.com/auth"]);
    return {
      subject: subjectSchema.parse(payload.sub),
      scopes: scopeClaims(payload),
      expiresAt: payload.exp * 1000,
      accountId: auth.success ? auth.data.chatgpt_account_id : undefined,
    };
  } catch {
    throw new Error("Invalid ChatGPT access token");
  }
}

const responseSchema = z.object({
  token_type: z.string().regex(/^Bearer$/i),
  access_token: accessToken,
  refresh_token: refreshToken.optional(),
  expires_in: z.int().positive().max(86_400),
  id_token: idToken.optional(),
  scope: z
    .string()
    .max(8192)
    .transform((value) => value.split(" "))
    .pipe(scopes)
    .optional(),
});
const invalidGrant = z.enum([
  "invalid_grant",
  "invalid_refresh_token",
  "token_expired",
  "refresh_token_expired",
  "refresh_token_invalidated",
  "refresh_token_reused",
]);
const terminal = z.object({ error: z.union([invalidGrant, z.object({ code: invalidGrant })]) });

const codexRefreshSchema = z.object({
  token_type: z
    .string()
    .regex(/^Bearer$/i)
    .optional(),
  access_token: accessToken.optional(),
  refresh_token: refreshToken.optional(),
  id_token: idToken.optional(),
  expires_in: z.int().positive().max(86_400).optional(),
  scope: z
    .string()
    .max(8192)
    .transform((value) => value.split(" "))
    .pipe(scopes)
    .optional(),
});

const codexAuthSchema = z.strictObject({
  auth_mode: z.literal("chatgpt"),
  OPENAI_API_KEY: z.string().max(4096).nullable(),
  tokens: z.strictObject({
    id_token: idToken,
    access_token: accessToken,
    refresh_token: refreshToken,
    oauth_provenance: z.strictObject({
      issuer: z.literal(issuer),
      client_id: credentialClientIdSchema,
    }),
    login_owner_id: opaque.max(255).optional(),
    account_id: opaque.max(255),
  }),
  last_refresh: z
    .string()
    .max(64)
    .refine((value) => !Number.isNaN(Date.parse(value)), "Invalid timestamp"),
});

export async function parseCodexAuth(raw: string, signal: AbortSignal): Promise<Credentials> {
  if (Buffer.byteLength(raw) > codexAuthBytes)
    throw new InvalidCodexAuth("Codex auth file too large");
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    throw new InvalidCodexAuth("Invalid Codex auth JSON");
  }
  const parsed = codexAuthSchema.safeParse(value);
  if (!parsed.success) throw new InvalidCodexAuth("Invalid Codex auth JSON");
  const { tokens } = parsed.data;
  const clientId = tokens.oauth_provenance.client_id;
  const keys = await signingKeys(signal);
  let subject: string;
  let access: Awaited<ReturnType<typeof verifyAccessToken>>;
  try {
    subject = await verifyIdentity(tokens.id_token, clientId, undefined, signal, keys, true);
    access = await verifyAccessToken(tokens.access_token, clientId, keys, true);
  } catch {
    throw new InvalidCodexAuth("Invalid Codex auth token");
  }
  if (
    access.subject !== subject ||
    (access.accountId !== undefined && access.accountId !== tokens.account_id)
  )
    throw new InvalidCodexAuth("Mismatched Codex account");
  if (isCodexClientId(clientId) && access.accountId !== tokens.account_id)
    throw new InvalidCodexAuth("Missing Codex account");
  const credentials = credentialsSchema.safeParse({
    clientId,
    subject,
    accessToken: tokens.access_token,
    refreshToken: tokens.refresh_token,
    idToken: tokens.id_token,
    expiresAt: access.expiresAt,
    scopes: access.scopes,
  });
  if (!credentials.success) throw new InvalidCodexAuth("Incomplete ChatGPT permissions");
  return credentials.data;
}

type Grant =
  | {
      kind: "authorization_code";
      code: string;
      redirectUri: string;
      pending: ReturnType<typeof begin>;
    }
  | { kind: "refresh_token"; previous: Credentials };

async function issue(clientId: string, grant: Grant, signal: AbortSignal): Promise<Credentials> {
  const started = Date.now();
  // Both the code and rotating refresh token are single-use. Never replay a
  // failed exchange, even when the response was lost in transit.
  const { status, body } = await request("/api/accounts/oauth/token", signal, {
    form: {
      client_id: clientId,
      grant_type: grant.kind,
      resource,
      ...(grant.kind === "authorization_code"
        ? {
            code: grant.code,
            code_verifier: grant.pending.verifier,
            redirect_uri: grant.redirectUri,
          }
        : { refresh_token: grant.previous.refreshToken }),
    },
  });
  let value: unknown;
  try {
    value = JSON.parse(body);
  } catch {
    throw new Error("Invalid ChatGPT authorization response");
  }
  if (status !== 200) {
    if ((status === 400 || status === 401) && terminal.safeParse(value).success) {
      throw new Reauthorize("ChatGPT authorization expired or was revoked. Sign in again.");
    }
    throw new Error(`ChatGPT authorization failed (HTTP ${status})`);
  }
  const parsed = responseSchema.safeParse(value);
  if (!parsed.success) throw new Error("Invalid ChatGPT token response");
  const tokens = parsed.data;
  const previous = grant.kind === "refresh_token" ? grant.previous : undefined;
  const granted = tokens.scope ?? previous?.scopes;
  const nonce = grant.kind === "authorization_code" ? grant.pending.nonce : undefined;
  const subject = tokens.id_token
    ? await verifyIdentity(tokens.id_token, clientId, nonce, signal)
    : previous?.subject;
  const identity = tokens.id_token ?? previous?.idToken;
  if (!identity || !subject || (previous && subject !== previous.subject)) {
    throw new Error("Missing or mismatched ChatGPT identity");
  }
  if (!granted || !allowsPlan(granted)) throw new PlanDisabled(subject);
  if (!tokens.refresh_token) throw new Error("Invalid ChatGPT token response");
  const expiresAt = started + tokens.expires_in * 1000;
  if (expiresAt <= Date.now()) throw new Error("Expired ChatGPT access token");
  return {
    clientId,
    subject,
    accessToken: tokens.access_token,
    refreshToken: tokens.refresh_token,
    idToken: identity,
    expiresAt,
    scopes: granted,
  };
}

export async function exchange(
  clientId: string,
  redirectUri: string,
  code: string,
  pending: ReturnType<typeof begin>,
  signal: AbortSignal,
): Promise<Credentials> {
  const query = new URL(pending.url).searchParams;
  const expected = query.get("client_id");
  if (
    !clientIdSchema.safeParse(clientId).success ||
    (expected !== registration && expected !== clientId) ||
    query.get("redirect_uri") !== redirectUri ||
    query.get("nonce") !== pending.nonce ||
    !authorizationCode.safeParse(code).success
  )
    throw new Error("Invalid ChatGPT authorization callback");
  return issue(clientId, { kind: "authorization_code", code, redirectUri, pending }, signal);
}

function savedCredentials(credentials: Credentials) {
  const parsed = credentialsSchema.safeParse(credentials);
  if (!parsed.success) throw new Error("Invalid saved ChatGPT credentials");
  return parsed.data;
}

async function renewCodex(previous: Credentials, signal: AbortSignal): Promise<Credentials> {
  const started = Date.now();
  const { status, body } = await request("/oauth/token", signal, {
    json: {
      client_id: previous.clientId,
      grant_type: "refresh_token",
      refresh_token: previous.refreshToken,
    },
  });
  let value: unknown;
  try {
    value = JSON.parse(body);
  } catch {
    throw new Error("Invalid ChatGPT authorization response");
  }
  if (status !== 200) {
    if ((status === 400 || status === 401) && terminal.safeParse(value).success) {
      throw new Reauthorize("ChatGPT authorization expired or was revoked. Sign in again.");
    }
    throw new Error(`ChatGPT authorization failed (HTTP ${status})`);
  }
  const parsed = codexRefreshSchema.safeParse(value);
  if (!parsed.success) throw new Error("Invalid ChatGPT token response");
  const tokens = parsed.data;
  const accessTokenValue = tokens.access_token;
  if (!accessTokenValue) throw new Error("Invalid ChatGPT token response");
  if (tokens.token_type && !/^Bearer$/i.test(tokens.token_type))
    throw new Error("Invalid ChatGPT token response");
  const subject = tokens.id_token
    ? await verifyIdentity(tokens.id_token, previous.clientId, undefined, signal)
    : previous.subject;
  if (subject !== previous.subject) throw new Error("Missing or mismatched ChatGPT identity");
  let claims: ReturnType<typeof decodeJwt>;
  try {
    claims = decodeJwt(accessTokenValue);
  } catch {
    throw new Error("Invalid ChatGPT token response");
  }
  if (claims["client_id"] !== previous.clientId || claims.sub !== subject)
    throw new Error("Missing or mismatched ChatGPT identity");
  const expiresAt =
    typeof claims.exp === "number" && Number.isSafeInteger(claims.exp)
      ? claims.exp * 1000
      : tokens.expires_in
        ? started + tokens.expires_in * 1000
        : 0;
  if (expiresAt <= Date.now()) throw new Error("Expired ChatGPT access token");
  const result = credentialsSchema.safeParse({
    ...previous,
    idToken: tokens.id_token ?? previous.idToken,
    accessToken: accessTokenValue,
    refreshToken: tokens.refresh_token ?? previous.refreshToken,
    expiresAt,
    scopes: tokens.scope ?? previous.scopes,
  });
  if (!result.success) throw new Error("Invalid ChatGPT token response");
  return result.data;
}

export async function renew(credentials: Credentials, signal: AbortSignal): Promise<Credentials> {
  const previous = savedCredentials(credentials);
  return isCodexClientId(previous.clientId)
    ? renewCodex(previous, signal)
    : issue(previous.clientId, { kind: "refresh_token", previous }, signal);
}

export async function revoke(credentials: Credentials, signal: AbortSignal): Promise<void> {
  const { clientId, refreshToken } = savedCredentials(credentials);
  const codex = isCodexClientId(clientId);
  const body: RequestBody = codex
    ? {
        json: {
          token: refreshToken,
          token_type_hint: "refresh_token",
          client_id: clientId,
        },
      }
    : {
        form: {
          token: refreshToken,
          token_type_hint: "refresh_token",
          client_id: clientId,
        },
      };
  // Revocation is idempotent, including when the first reply went missing.
  for (let attempt = 0; attempt < 2 && !signal.aborted; attempt++) {
    const result = await request(
      codex ? "/oauth/revoke" : "/api/accounts/oauth/revoke",
      signal,
      body,
    ).catch(() => undefined);
    if (
      codex
        ? result && result.status >= 200 && result.status < 300
        : result?.status === 200 && result.body === ""
    )
      return;
    if (result && result.status < 500) break;
    if (attempt === 0) await sleep(500, undefined, { signal }).catch(() => undefined);
  }
  throw new Error("ChatGPT session revocation was not confirmed");
}
