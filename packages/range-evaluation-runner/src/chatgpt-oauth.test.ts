import { createHash, randomUUID } from "node:crypto";
import { exportJWK, generateKeyPair, SignJWT } from "jose";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import {
  begin,
  credentialsSchema,
  exchange,
  InvalidCodexAuth,
  parseCodexAuth,
  Reauthorize,
  renew,
  revoke,
  type Credentials,
} from "./chatgpt-oauth.ts";

const issuer = "https://auth.openai.com";
const resource = "https://api.openai.com/v1";
const host = "urn:uuid:" + randomUUID();
const redirect = "http://127.0.0.1:1455/auth/callback";
const clientId = "oaiapp_fixture";
const subject = "user-registered";
const scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct";
const pending = begin(host, redirect);
const network = vi.fn<typeof fetch>();
const signal = () => AbortSignal.timeout(3000);
const login = () => exchange(clientId, redirect, "sensitive-code", pending, signal());

// Exercise the real key selection and signature verification without contacting
// OpenAI or persisting private keys, authorization codes or credentials.
const { privateKey, publicKey } = await generateKeyPair("RS256");
const jwks = { keys: [{ ...(await exportJWK(publicKey)), kid: "current", use: "sig" }] };
const now = Math.floor(Date.now() / 1000);
function sign(claims: Record<string, unknown> = {}) {
  return new SignJWT({
    iss: issuer,
    aud: clientId,
    sub: subject,
    iat: now,
    exp: now + 3600,
    nonce: pending.nonce,
    ...claims,
  })
    .setProtectedHeader({ alg: "RS256", kid: "current" })
    .sign(privateKey);
}
const tokens = {
  access_token: "sensitive-access",
  refresh_token: "sensitive-refresh",
  id_token: await sign(),
  token_type: "Bearer",
  scope,
  expires_in: 3600,
};
const saved: Credentials = {
  clientId,
  subject,
  accessToken: tokens.access_token,
  refreshToken: tokens.refresh_token,
  idToken: tokens.id_token,
  scopes: scope.split(" "),
  expiresAt: now * 1000,
};
async function codexAuth({
  clientId: oauthClientId = clientId,
  tokenScope = scope,
  accessClaims = {},
  idClaims = {},
  accountId = "account-1",
}: {
  clientId?: string;
  tokenScope?: string | null;
  accessClaims?: Record<string, unknown>;
  idClaims?: Record<string, unknown>;
  accountId?: string;
} = {}) {
  const id = await new SignJWT({
    iss: issuer,
    aud: oauthClientId,
    sub: subject,
    iat: now,
    exp: now + 3600,
    ...idClaims,
  })
    .setProtectedHeader({ alg: "RS256", kid: "current" })
    .sign(privateKey);
  const access = await new SignJWT({
    iss: issuer,
    aud: resource,
    sub: subject,
    client_id: oauthClientId,
    iat: now,
    exp: now + 3600,
    ...(tokenScope === null ? {} : { scope: tokenScope }),
    "https://api.openai.com/auth": { chatgpt_account_id: accountId },
    ...accessClaims,
  })
    .setProtectedHeader({ alg: "RS256", kid: "current" })
    .sign(privateKey);
  return {
    auth_mode: "chatgpt",
    OPENAI_API_KEY: null,
    tokens: {
      id_token: id,
      access_token: access,
      refresh_token: "codex-refresh",
      oauth_provenance: { issuer, client_id: oauthClientId },
      login_owner_id: "login-owner",
      account_id: accountId,
    },
    last_refresh: "2026-12-15T12:34:56.123456Z",
  };
}
const replacement = {
  access_token: "new-access",
  refresh_token: "new-refresh",
  token_type: "bearer",
  expires_in: 3600,
};

function respond(payload: unknown, keys = jwks) {
  network.mockResolvedValueOnce(Response.json(payload)).mockResolvedValueOnce(Response.json(keys));
}

beforeEach(() => {
  vi.stubGlobal("fetch", network.mockReset());
});
afterEach(() => {
  vi.unstubAllGlobals();
});

async function checkForm(endpoint: "token" | "revoke", fields: Record<string, string>) {
  const [url, options] = network.mock.calls[0]!;
  expect(url).toBe(issuer + "/api/accounts/oauth/" + endpoint);
  expect(options).toMatchObject({ method: "POST", redirect: "error", credentials: "omit" });
  const request = new Request(url, options);
  expect(request.headers.has("authorization")).toBe(false);
  expect(request.headers.get("content-type")).toContain("application/x-www-form-urlencoded");
  expect(Object.fromEntries(await request.formData())).toEqual(fields);
}

describe("ChatGPT sign-in", () => {
  it("binds a fresh S256 transaction to the host and distinguishes reauthorization", () => {
    const url = new URL(pending.url);
    expect(url.origin + url.pathname).toBe(issuer + "/api/accounts/authorize");
    const params = {
      client_id: "dynamic_agent_client",
      ext_agent_host_id: host,
      response_type: "code",
      redirect_uri: redirect,
      scope,
      resource,
      state: pending.state,
      nonce: pending.nonce,
      code_challenge_method: "S256",
      code_challenge: createHash("sha256").update(pending.verifier).digest("base64url"),
    };
    expect(Object.fromEntries(url.searchParams)).toEqual({
      ...params,
      agent_name_hint: "Ainigma Range",
    });
    const returning = begin(host, redirect, clientId);
    for (const field of ["state", "nonce", "verifier"] as const) {
      expect(returning[field]).toMatch(/^[\w-]{43,128}$/);
      expect(returning[field]).not.toBe(pending[field]);
    }
    expect(Object.fromEntries(new URL(returning.url).searchParams)).toEqual({
      ...params,
      client_id: clientId,
      state: returning.state,
      nonce: returning.nonce,
      code_challenge: createHash("sha256").update(returning.verifier).digest("base64url"),
    });
  });

  it("refuses insecure callbacks and swapped registrations before sending a code", async () => {
    expect(() => begin("personal@example.org", redirect)).toThrow();
    expect(() => begin(host, "http://localhost:1455/auth/callback")).toThrow();
    expect(() => begin(host, redirect + "?extra=1")).toThrow();
    expect(() => begin(host, redirect, "dynamic_agent_client")).toThrow();
    const returning = begin(host, redirect, clientId);
    for (const id of ["dynamic_agent_client", "oaiapp_other", ""]) {
      await expect(exchange(id, redirect, "code", returning, signal())).rejects.toThrow(/callback/);
    }
    await expect(exchange(clientId, redirect + "/", "code", pending, signal())).rejects.toThrow(
      /callback/,
    );
    expect(network).not.toHaveBeenCalled();
  });

  it("sends a public-client grant and returns only verified credentials with absolute expiry", async () => {
    respond(tokens);
    const start = Date.now();
    const result = await login();
    expect(result.expiresAt).toBeGreaterThanOrEqual(start + 3_600_000);
    expect(result.expiresAt).toBeLessThanOrEqual(Date.now() + 3_600_000);
    expect(result).toStrictEqual({ ...saved, expiresAt: result.expiresAt });
    await checkForm("token", {
      client_id: clientId,
      grant_type: "authorization_code",
      code: "sensitive-code",
      code_verifier: pending.verifier,
      redirect_uri: redirect,
      resource,
    });
    expect(network).toHaveBeenNthCalledWith(
      2,
      issuer + "/.well-known/jwks.json",
      expect.objectContaining({ redirect: "error" }),
    );
    expect(network).toHaveBeenCalledTimes(2);
  });

  it.each([
    { iss: issuer + ".example" },
    { aud: "oaiapp_other" },
    { aud: [clientId, "another"] },
    { azp: "oaiapp_unrelated" },
    { sub: " " },
    { exp: now - 60 },
    { exp: undefined },
    { iat: now + 600 },
    { iat: undefined },
    { nonce: "different" },
    { nonce: undefined },
  ])("rejects a signed token with invalid claims %o", async (claims) => {
    respond({ ...tokens, id_token: await sign(claims) });
    await expect(login()).rejects.toThrow(/^Invalid ChatGPT identity token$/);
  });

  it("rejects a different signing key with the same kid", async () => {
    const other = await generateKeyPair("RS256");
    respond(tokens, {
      keys: [{ ...(await exportJWK(other.publicKey)), kid: "current", use: "sig" }],
    });
    await expect(login()).rejects.toThrow(/^Invalid ChatGPT identity token$/);
  });

  it.each([
    { id_token: undefined },
    { expires_in: 0 },
    { expires_in: 1.1 },
    { access_token: "token\r\n" },
    { refresh_token: "" },
    { token_type: "Basic" },
    { scope: undefined },
    { scope: scope + ".unrelated" },
    { scope: "openid profile email" },
  ])("requires the actual plan grant, identity and renewable bearer tokens %o", async (change) => {
    respond({ ...tokens, ...change });
    await expect(login()).rejects.toThrow(/ChatGPT/);
  });

  it("prevents saved credentials from changing the grant or adding untrusted configuration", () => {
    for (const change of [
      { issuer: "https://attacker.example" },
      { clientId: "dynamic_agent_client" },
      { subject: " " },
      { scopes: ["openid"] },
      { expiresAt: 0 },
      { accessToken: "a\nb" },
    ])
      expect(credentialsSchema.safeParse({ ...saved, ...change }).success).toBe(false);
  });
});

describe("ChatGPT credential rotation and revocation", () => {
  it("posts only the saved refresh grant and preserves identity and scopes when omitted", async () => {
    network.mockResolvedValueOnce(Response.json(replacement));
    const result = await renew(saved, signal());
    expect(result).toEqual({
      ...saved,
      accessToken: "new-access",
      refreshToken: "new-refresh",
      expiresAt: result.expiresAt,
    });
    expect(result.expiresAt).toBeGreaterThan(saved.expiresAt);
    expect(network).toHaveBeenCalledTimes(1);
    await checkForm("token", {
      grant_type: "refresh_token",
      client_id: clientId,
      refresh_token: saved.refreshToken,
      resource,
    });
  });

  it("accepts a verified replacement ID token and a changed valid grant", async () => {
    const id = await sign({ nonce: undefined });
    const grant = scope.replace("email ", "");
    respond({ ...replacement, id_token: id, scope: grant });
    await expect(renew(saved, signal())).resolves.toMatchObject({
      subject,
      idToken: id,
      scopes: grant.split(" "),
    });
  });

  it("rejects account switches, missing replacements and withdrawn permissions", async () => {
    respond({ ...replacement, id_token: await sign({ sub: "another" }) });
    await expect(renew(saved, signal())).rejects.toThrow(/mismatched/);
    network.mockResolvedValueOnce(Response.json({ ...replacement, refresh_token: undefined }));
    await expect(renew(saved, signal())).rejects.toThrow(/token response/);
    network.mockResolvedValueOnce(Response.json({ ...replacement, scope: "malformed\nscope" }));
    await expect(renew(saved, signal())).rejects.toThrow(/token response/);
    network.mockResolvedValueOnce(Response.json({ ...replacement, scope: "openid" }));
    await expect(renew(saved, signal())).rejects.toBeInstanceOf(Reauthorize);
  });

  it.each([
    "invalid_grant",
    "invalid_refresh_token",
    "token_expired",
    "refresh_token_expired",
    "refresh_token_invalidated",
    { code: "refresh_token_reused" },
  ])("requires a fresh sign-in for %o", async (error) => {
    network.mockResolvedValueOnce(
      Response.json({ error, error_description: "sensitive" }, { status: 400 }),
    );
    await expect(renew(saved, signal())).rejects.toBeInstanceOf(Reauthorize);
    expect(network).toHaveBeenCalledTimes(1);
  });

  it.each([400, 429, 503])(
    "keeps the saved grant on HTTP %i without replaying it",
    async (status) => {
      const error = status === 400 ? "invalid_client" : "invalid_grant";
      network.mockResolvedValueOnce(
        Response.json({ error, error_description: "sensitive" }, { status }),
      );
      const result = renew(saved, signal());
      await expect(result).rejects.not.toBeInstanceOf(Reauthorize);
      await expect(result).rejects.toThrow(`ChatGPT authorization failed (HTTP ${status})`);
      expect(network).toHaveBeenCalledTimes(1);
    },
  );

  it("caps streamed replies even when the JSON would otherwise be valid", async () => {
    network.mockResolvedValueOnce(Response.json({ ...replacement, padding: "x".repeat(131_072) }));
    await expect(renew(saved, signal())).rejects.toThrow(/^ChatGPT authorization request failed$/);
    expect(network).toHaveBeenCalledTimes(1);
  });

  it("suppresses private response, network and cancellation details", async () => {
    network
      .mockResolvedValueOnce(new Response("sensitive invalid JSON"))
      .mockRejectedValueOnce(new Error("sensitive network error"));
    await expect(login()).rejects.toThrow(/^Invalid ChatGPT authorization response$/);
    await expect(login()).rejects.toThrow(/^ChatGPT authorization request failed$/);
    await expect(renew(saved, AbortSignal.abort("sensitive reason"))).rejects.toThrow(
      /^ChatGPT authorization cancelled or timed out$/,
    );
    expect(network).toHaveBeenCalledTimes(2);
  });

  it("imports a complete Codex auth JSON as the same saved credential shape", async () => {
    const auth = await codexAuth();
    network.mockResolvedValueOnce(Response.json(jwks));
    const result = await parseCodexAuth(JSON.stringify(auth), signal());
    expect(result).toEqual({
      clientId,
      subject,
      accessToken: auth.tokens.access_token,
      refreshToken: auth.tokens.refresh_token,
      idToken: auth.tokens.id_token,
      expiresAt: (now + 3600) * 1000,
      scopes: scope.split(" "),
    });
    expect(network).toHaveBeenCalledTimes(1);
    expect(network.mock.calls[0]?.[0]).toBe(issuer + "/.well-known/jwks.json");
  });

  it("accepts an expired Codex login while its refresh token remains", async () => {
    const auth = await codexAuth({
      accessClaims: { iat: now - 7200, exp: now - 3600 },
      idClaims: { iat: now - 7200, exp: now - 3600 },
    });
    network.mockResolvedValueOnce(Response.json(jwks));
    await expect(parseCodexAuth(JSON.stringify(auth), signal())).resolves.toMatchObject({
      accessToken: auth.tokens.access_token,
      expiresAt: (now - 3600) * 1000,
    });
  });

  it.each([
    ["bad mode", { auth_mode: "apikey" }],
    ["missing token", { tokens: { id_token: "a.b.c" } }],
  ])("rejects an incomplete or mismatched Codex login: %s", async (_name, change) => {
    const auth = await codexAuth();
    const candidate = { ...auth, ...change };
    network.mockResolvedValueOnce(Response.json(jwks));
    await expect(parseCodexAuth(JSON.stringify(candidate), signal())).rejects.toBeInstanceOf(
      InvalidCodexAuth,
    );
  });

  it("rejects an unsupported Codex OAuth authority", async () => {
    const auth = await codexAuth();
    auth.tokens.oauth_provenance = { issuer, client_id: "oaiapp_other" };
    network.mockResolvedValueOnce(Response.json(jwks));
    await expect(parseCodexAuth(JSON.stringify(auth), signal())).rejects.toBeInstanceOf(
      InvalidCodexAuth,
    );
  });

  it("rejects Codex tokens without the required plan permissions or matching account", async () => {
    const auth = await codexAuth({ tokenScope: "openid profile email offline_access" });
    network.mockResolvedValueOnce(Response.json(jwks));
    await expect(parseCodexAuth(JSON.stringify(auth), signal())).rejects.toBeInstanceOf(
      InvalidCodexAuth,
    );
    const mismatch = await codexAuth({
      accessClaims: {
        "https://api.openai.com/auth": { chatgpt_account_id: "another-account" },
      },
    });
    network.mockResolvedValueOnce(Response.json(jwks));
    await expect(parseCodexAuth(JSON.stringify(mismatch), signal())).rejects.toBeInstanceOf(
      InvalidCodexAuth,
    );
  });

  it("renews an imported Codex login through its recorded OAuth client", async () => {
    const imported = await codexAuth({
      clientId: "app_EMoamEEZ73f0CkXaXp7hrann",
      tokenScope: null,
      accessClaims: { scp: ["openid", "profile", "email", "offline_access"] },
    });
    network.mockResolvedValueOnce(Response.json(jwks));
    const previous = await parseCodexAuth(JSON.stringify(imported), signal());
    const replacement = await new SignJWT({
      iss: issuer,
      aud: resource,
      sub: subject,
      client_id: imported.tokens.oauth_provenance.client_id,
      iat: now,
      exp: now + 3600,
      scp: ["openid", "profile", "email", "offline_access"],
      "https://api.openai.com/auth": { chatgpt_account_id: "account-1" },
    })
      .setProtectedHeader({ alg: "RS256", kid: "current" })
      .sign(privateKey);
    network.mockResolvedValueOnce(
      Response.json({ access_token: replacement, refresh_token: "rotated-refresh" }),
    );
    const result = await renew(previous, signal());
    expect(result).toMatchObject({
      clientId: imported.tokens.oauth_provenance.client_id,
      accessToken: replacement,
      refreshToken: "rotated-refresh",
      expiresAt: (now + 3600) * 1000,
    });
    const [url, options] = network.mock.calls.at(-1)!;
    expect(url).toBe(issuer + "/oauth/token");
    expect(options).toMatchObject({ method: "POST" });
    if (typeof options?.body !== "string") throw new Error("Missing request body");
    expect(JSON.parse(options.body)).toEqual({
      client_id: imported.tokens.oauth_provenance.client_id,
      grant_type: "refresh_token",
      refresh_token: imported.tokens.refresh_token,
    });
  });

  it("cancels a stalled signing-key body after headers", async () => {
    const controller = new AbortController();
    const cancel = vi.fn();
    const body = new ReadableStream<Uint8Array>({ cancel });
    network.mockResolvedValueOnce(Response.json(tokens)).mockResolvedValueOnce(new Response(body));
    const result = exchange(clientId, redirect, "code", pending, controller.signal);
    await vi.waitFor(() => expect(body.locked).toBe(true));
    controller.abort(new Error("sensitive reason"));
    await expect(result).rejects.toThrow(/^ChatGPT authorization cancelled or timed out$/);
    expect(cancel).toHaveBeenCalledOnce();
  });

  it("retries idempotent revocation after a temporary error and accepts only empty HTTP 200", async () => {
    network
      .mockResolvedValueOnce(new Response(null, { status: 503 }))
      .mockResolvedValueOnce(new Response(null));
    await revoke(saved, signal());
    await checkForm("revoke", {
      client_id: clientId,
      token: saved.refreshToken,
      token_type_hint: "refresh_token",
    });
    expect(network).toHaveBeenCalledTimes(2);
    network
      .mockResolvedValueOnce(new Response("sensitive"))
      .mockResolvedValueOnce(new Response(null, { status: 204 }));
    await expect(revoke(saved, signal())).rejects.toThrow(/not confirmed/);
    await expect(revoke(saved, signal())).rejects.toThrow(/not confirmed/);
    expect(network).toHaveBeenCalledTimes(4);
  });
});
