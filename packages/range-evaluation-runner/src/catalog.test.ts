import { randomUUID } from "node:crypto";
import { chmod, mkdir, mkdtemp, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { createConnection } from "node:net";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { text } from "node:stream/consumers";
import { chatGuide, chatViewHelp, type components } from "@ainigma/range-client";
import { exportJWK, generateKeyPair, SignJWT } from "jose";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";
import { openCatalog } from "./catalog.ts";
import { chatgpt } from "./plan.ts";
import { createHost } from "./host.ts";
import { instanceSchema } from "./lifecycle.ts";
import { runHarness } from "./harness.ts";
import { policy } from "./fixture-policy.ts";
import { accessToken, installation } from "./chatgpt-profile.ts";
import * as vault from "./chatgpt-vault.ts";

const browser = globalThis.fetch;
const clientId = "oaiapp_fixture";
const provider = vi.fn<typeof fetch>();
const owner = randomUUID();
let stored: string | null;
const readVault = vi.fn(async () => stored);
const writeVault = vi.fn(async (expected: string | null, profile: string) => {
  if (expected !== stored) throw new Error("Vault profile changed");
  stored = profile;
});
let home: string;
let legacy: string;
let catalog: Awaited<ReturnType<typeof openCatalog>>;
function send(line: string) {
  const socket = createConnection(catalog.path);
  socket.setTimeout(3000, () => socket.destroy());
  socket.write(line + "\n");
  return socket;
}
async function command(line: string) {
  return (await text(send(line))).trim();
}
async function start() {
  const url = await command("connect");
  expect(url).toMatch(/^http:\/\/127\.0\.0\.1:[0-9]+\/connect\/[0-9a-f]{64}$/);
  const response = await browser(url, { redirect: "manual" });
  expect(response.status).toBe(303);
  expect((await browser(url, { redirect: "manual" })).status).toBe(400);
  const consent = new URL(response.headers.get("location")!);
  expect(consent.origin).toBe("https://auth.openai.com");
  const query = consent.searchParams;
  const callback = new URL(query.get("redirect_uri")!);
  callback.searchParams.set("state", query.get("state")!);
  callback.searchParams.set("code", "one-time-private-code");
  callback.searchParams.set("client_id", clientId);
  const cookie = response.headers.get("set-cookie")!.split(";")[0]!;
  return {
    query,
    callback,
    complete: () => browser(callback, { headers: { cookie }, redirect: "manual" }),
  };
}
const listing = () =>
  Response.json({
    models: [
      { slug: "test-model", display_name: "Test Model", visibility: "list", internal: "private" },
    ],
  });

function completed(text: string) {
  const response = {
    type: "response.completed",
    response: {
      status: "completed",
      model: "test-model",
      usage: { input_tokens: 27, output_tokens: 7 },
      output: [
        {
          type: "message",
          role: "assistant",
          status: "completed",
          content: [{ type: "output_text", text }],
        },
      ],
    },
  };
  return new Response("data: " + JSON.stringify(response) + "\n\n", {
    headers: { "content-type": "text/event-stream" },
  });
}

function turn(intent: components["schemas"]["ChatIntent"] = "help_models") {
  return { request_id: randomUUID(), provider: "chatgpt", model: "test-model", intent };
}

async function pendingChat() {
  const started = Promise.withResolvers<AbortSignal>();
  const delayed = Promise.withResolvers<Response>();
  provider.mockResolvedValueOnce(listing()).mockImplementationOnce((_url, options) => {
    started.resolve(options!.signal!);
    return delayed.promise;
  });
  const request = JSON.stringify(turn());
  const socket = send(request);
  const reply = text(socket);
  const signal = await started.promise;
  return {
    request,
    socket,
    reply,
    signal,
    finish: () => delayed.resolve(completed('{"text":"Late reply","tool":"help"}')),
  };
}

async function codexAuthFixture() {
  const now = Math.floor(Date.now() / 1000);
  const importedClientId = "app_EMoamEEZ73f0CkXaXp7hrann";
  const scopes = ["openid", "profile", "email", "offline_access"];
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const id = await new SignJWT({
    iss: "https://auth.openai.com",
    aud: importedClientId,
    sub: "imported-subject",
    iat: now,
    exp: now + 3600,
  })
    .setProtectedHeader({ alg: "RS256", kid: "key" })
    .sign(privateKey);
  const access = await new SignJWT({
    iss: "https://auth.openai.com",
    aud: "https://api.openai.com/v1",
    sub: "imported-subject",
    client_id: importedClientId,
    scp: scopes,
    iat: now,
    exp: now + 3600,
    "https://api.openai.com/auth": { chatgpt_account_id: "imported-account" },
  })
    .setProtectedHeader({ alg: "RS256", kid: "key" })
    .sign(privateKey);
  return {
    access,
    clientId: importedClientId,
    scopes,
    jwks: { keys: [{ ...(await exportJWK(publicKey)), kid: "key", use: "sig" }] },
    raw: JSON.stringify({
      auth_mode: "chatgpt",
      OPENAI_API_KEY: null,
      tokens: {
        id_token: id,
        access_token: access,
        refresh_token: "imported-refresh",
        oauth_provenance: { issuer: "https://auth.openai.com", client_id: importedClientId },
        login_owner_id: "imported-login",
        account_id: "imported-account",
      },
      last_refresh: "2026-12-15T12:34:56.123456Z",
    }),
  };
}

async function authorize(consent = true) {
  const { query, complete } = await start();
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const id = await new SignJWT({ nonce: query.get("nonce") })
    .setIssuer("https://auth.openai.com")
    .setAudience(clientId)
    .setSubject("private-subject")
    .setIssuedAt()
    .setExpirationTime("1h")
    .setProtectedHeader({ alg: "RS256", kid: "key" })
    .sign(privateKey);
  provider
    .mockResolvedValueOnce(
      Response.json({
        token_type: "Bearer",
        id_token: id,
        scope: consent ? query.get("scope") : "openid profile email",
        access_token: "private-access",
        refresh_token: consent ? "private-refresh" : undefined,
        expires_in: 3600,
      }),
    )
    .mockResolvedValueOnce(
      Response.json({ keys: [{ ...(await exportJWK(publicKey)), kid: "key", use: "sig" }] }),
    );
  if (consent) provider.mockResolvedValueOnce(listing());
  const done = await complete();
  expect(await done.text()).toContain(consent ? "ChatGPT connected" : "ChatGPT plan access is off");
  expect((await complete()).status).toBe(404);
  return query;
}

describe.runIf(process.platform === "linux")("local ChatGPT connection", () => {
  beforeEach(async () => {
    home = await mkdtemp("/tmp/ainigma-plan-test-");
    legacy = join(home, ".local/state/ainigma/chatgpt/connection.json");
    vi.stubEnv("HOME", home);
    vi.stubEnv("RANGE_DATABASE_URL", undefined);
    vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", undefined);
    expect(homedir()).toBe(home);
    stored = null;
    vi.spyOn(vault, "chatgptVault").mockReturnValue({
      owner,
      read: readVault.mockReset(),
      write: writeVault.mockReset(),
    });
    vi.stubGlobal("fetch", provider.mockReset());
    catalog = await openCatalog(home);
  });
  afterEach(async () => {
    await catalog?.close();
    vi.restoreAllMocks();
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
    await rm(home, { recursive: true, force: true });
  });

  describe("Vault profiles", () => {
    const token = () => accessToken(AbortSignal.timeout(2000));

    async function legacyGrant() {
      await authorize();
      const raw = stored!;
      await mkdir(dirname(legacy), { recursive: true, mode: 0o700 });
      await writeFile(legacy, raw, { mode: 0o600 });
      provider.mockClear();
      writeVault.mockClear();
      stored = null;
      return raw;
    }

    it("seeds only a host ID and imports only the original host-only format automatically", async () => {
      expect(Object.keys(JSON.parse(stored!))).toEqual(["hostId"]);
      stored = null;
      const hostId = "urn:uuid:" + randomUUID();
      await mkdir(dirname(legacy), { recursive: true, mode: 0o700 });
      await writeFile(legacy, `{"hostId":"private","hostId":"${hostId}"}`, { mode: 0o600 });
      await expect(installation()).rejects.toThrow("ChatGPT profile unavailable");
      expect(stored).toBeNull();
      await writeFile(legacy, JSON.stringify({ hostId }));
      expect((await installation()).hostId).toBe(hostId);
      await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
    });

    it("requires an explicit matching operator, verifies the import and preserves identity", async () => {
      const raw = await legacyGrant();
      for (const other of [undefined, randomUUID()]) {
        vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", other);
        await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      }
      expect(writeVault.mock.calls.length).toBe(0);
      expect(provider.mock.calls.length).toBe(0);
      vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", owner);
      expect((await token()) === "private-access").toBe(true);
      expect(stored === raw).toBe(true);
      await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
      vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", undefined);
      expect((await installation()).hostId).toBe(JSON.parse(raw).hostId);
      expect(writeVault.mock.calls.length).toBe(1);
    });

    it("keeps the original and refuses fallback on unsafe files, conflict or failed verification", async () => {
      const raw = await legacyGrant();
      vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", owner);
      await chmod(legacy, 0o644);
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      await chmod(legacy, 0o600);
      stored = JSON.stringify({ hostId: "urn:uuid:" + randomUUID() });
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      expect(writeVault.mock.calls.length).toBe(0);
      stored = null;
      writeVault.mockRejectedValueOnce(new vault.UnconfirmedVaultWrite("private diagnostic"));
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      readVault.mockResolvedValueOnce(null).mockResolvedValueOnce(null);
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      expect((await readFile(legacy, "utf8")) === raw).toBe(true);
      expect(provider.mock.calls.length).toBe(0);
      // The write committed, so recovery verifies the same value without overwriting it.
      writeVault.mockClear();
      expect((await token()) === "private-access").toBe(true);
      expect(writeVault.mock.calls.length).toBe(0);
      await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
    });

    it("leaves a replaced legacy file alone and rejects invalid profile data", async () => {
      const raw = await legacyGrant();
      vi.stubEnv("RANGE_CHATGPT_MIGRATE_OWNER", owner);
      const replacement = JSON.stringify({ ...JSON.parse(raw), subject: "different-subject" });
      readVault.mockImplementationOnce(async () => {
        await writeFile(legacy + ".new", replacement, { mode: 0o600 });
        await rename(legacy + ".new", legacy);
        return null;
      });
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      expect((await readFile(legacy, "utf8")) === replacement).toBe(true);
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      await rm(legacy);
      stored = replacement;
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      expect(provider.mock.calls.length).toBe(0);
    });

    it("imports a complete Codex auth JSON into the same Vault profile and signs in", async () => {
      const auth = await codexAuthFixture();
      const before = JSON.parse(stored!).hostId;
      provider.mockResolvedValueOnce(Response.json(auth.jwks)).mockResolvedValueOnce(listing());
      expect(await command("import " + auth.raw)).toBe("ok");
      const profile = JSON.parse(stored!);
      expect(profile).toMatchObject({
        hostId: before,
        clientId: auth.clientId,
        subject: "imported-subject",
        credentials: {
          clientId: auth.clientId,
          subject: "imported-subject",
          accessToken: auth.access,
          refreshToken: "imported-refresh",
          idToken: expect.any(String),
          expiresAt: expect.any(Number),
          scopes: auth.scopes,
        },
      });
      const snapshot = JSON.parse(await readFile(catalog.file, "utf8"));
      expect(snapshot.providers).toMatchObject([
        { id: "chatgpt", status: "discovered", models: [{ id: "test-model" }] },
      ]);
      expect(await accessToken(AbortSignal.timeout(2000))).toBe(auth.access);
    });

    it("rejects an incomplete import without changing the saved profile", async () => {
      const before = stored;
      expect(await command('import {"auth_mode":"apikey"}')).toBe("invalid");
      expect(stored).toBe(before);
      expect(provider).not.toHaveBeenCalled();
    });

    it("rejects a pending sign-in if the Vault installation was replaced", async () => {
      const { complete } = await start();
      stored = JSON.stringify({ hostId: "urn:uuid:" + randomUUID() });
      expect(await (await complete()).text()).toContain("not confirmed");
      expect(provider.mock.calls.length).toBe(0);
    });

    async function prepareRenewal() {
      await authorize();
      const expired = JSON.parse(stored!);
      expired.credentials.expiresAt = Date.now();
      stored = JSON.stringify(expired, null, 2);
      readVault.mockClear();
      writeVault.mockClear();
      provider.mockClear().mockResolvedValueOnce(
        Response.json({
          token_type: "Bearer",
          access_token: "rotated-access",
          refresh_token: "rotated-refresh",
          expires_in: 3600,
        }),
      );
    }

    it("serializes rotating grants and uses exact prior text for each update", async () => {
      await prepareRenewal();
      const replies = await Promise.all([token(), token(), token()]);
      expect(replies.every((grant) => grant === "rotated-access")).toBe(true);
      expect(provider.mock.calls.length).toBe(1);
      expect(writeVault.mock.calls.length).toBe(1);
      expect(stored?.includes("rotated-refresh")).toBe(true);
      await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
    });

    it.each(["before", "after"])(
      "recovers a lost reply %s commit without another exchange",
      async (when) => {
        await prepareRenewal();
        writeVault.mockImplementationOnce(async (_, next) => {
          if (when === "after") stored = next;
          throw new vault.UnconfirmedVaultWrite();
        });
        expect((await token()) === "rotated-access").toBe(true);
        expect(stored?.includes("rotated-refresh")).toBe(true);
        expect(provider.mock.calls.length).toBe(1);
        expect(readVault.mock.calls.length).toBe(2);
        expect(writeVault.mock.calls.length).toBe(when === "before" ? 2 : 1);
        if (when === "before") {
          const [first, retry] = writeVault.mock.calls;
          expect(first![0] === retry![0] && first![1] === retry![1]).toBe(true);
        }
      },
    );

    it("stops after one unconfirmed retry and withholds the rotated token", async () => {
      await prepareRenewal();
      writeVault.mockRejectedValue(new vault.UnconfirmedVaultWrite());
      await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
      expect(provider.mock.calls.length).toBe(1);
      expect(readVault.mock.calls.length).toBe(2);
      expect(writeVault.mock.calls.length).toBe(2);
    });

    it.each(["conflict", "unconfirmed"])(
      "preserves another writer's update on %s",
      async (failure) => {
        await prepareRenewal();
        const { hostId, subject } = JSON.parse(stored!);
        const signedOut = JSON.stringify({ hostId, clientId, subject });
        writeVault.mockImplementationOnce(async () => {
          stored = signedOut;
          if (failure === "unconfirmed") throw new vault.UnconfirmedVaultWrite();
          throw new Error("Vault profile changed");
        });
        await expect(token()).rejects.toThrow("ChatGPT profile unavailable");
        expect(stored === signedOut).toBe(true);
        expect(provider.mock.calls.length).toBe(1);
        expect(readVault.mock.calls.length).toBe(failure === "conflict" ? 1 : 2);
        expect(writeVault.mock.calls.length).toBe(1);
        await expect(token()).rejects.toMatchObject({ code: "PLAN_SIGN_IN" });
      },
    );
  });

  describe("private operator chat", () => {
    it("allows only canonical single intents and currently published models before accessing the plan", async () => {
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).not.toHaveBeenCalled();
      await authorize();
      provider.mockClear();
      const request = turn();
      const line = JSON.stringify(request);
      for (const invalid of [
        "private pasted text",
        "x".repeat(513),
        line + "\n" + line,
        line + "\r",
        line.replace("{", '{"intent":"private",'),
        JSON.stringify({ ...request, prompt: "private" }),
        JSON.stringify({ ...request, arguments: { model: "test-model" } }),
        JSON.stringify({ ...request, intent: "constructor" }),
        JSON.stringify({ ...request, intent: "help_models\nprivate" }),
        JSON.stringify({ ...request, view: null }),
        JSON.stringify({ ...request, view: "constructor" }),
        JSON.stringify({ ...request, view: "releases" }),
        JSON.stringify({ ...request, view: "run\nprivate" }),
        JSON.stringify({ ...request, view: `run/${randomUUID()}` }),
        JSON.stringify({ ...request, view: { run: null } }),
        JSON.stringify({ ...request, view: "agents", history: ["private"] }),
        line.replace("}", ',"view":"run","view":"agents"}'),
        line.replace("{", '{"view":"overview",'),
        JSON.stringify({ ...request, request_id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA" }),
        JSON.stringify({ ...request, request_id: "not-an-id" }),
        JSON.stringify({ ...turn(), provider: "codex" }),
        JSON.stringify({ ...turn(), model: "unpublished-model" }),
      ]) {
        expect(await text(send(invalid))).toEqual("error\n");
      }
      expect(provider).not.toHaveBeenCalled();
      provider.mockResolvedValueOnce(Response.json({ models: [] }));
      expect(await command("refresh")).toBe("ok");
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).toHaveBeenCalledOnce();
    });

    it("adds only the selected static section guide to an ordinary turn", async () => {
      await authorize();
      provider.mockClear();
      async function ask(
        view?: string,
        intent: components["schemas"]["ChatIntent"] = "help_usage",
      ) {
        const request = { ...turn(intent), view };
        const reply = JSON.stringify({ text: "Earlier reply", tool: "help" });
        provider.mockResolvedValueOnce(listing()).mockResolvedValueOnce(completed(reply));
        expect(await command(JSON.stringify(request))).toBe(reply);
        const body = provider.mock.calls.at(-1)![1]?.body;
        if (typeof body !== "string") throw new Error("Missing inference body");
        const { input, tools } = JSON.parse(body);
        expect(tools).toEqual([]);
        expect(input).toEqual([{ role: "user", content: expect.any(String) }]);
        const prompt: string = input[0].content;
        expect(prompt).not.toContain(request.request_id);
        expect(prompt).not.toMatch(/https?:|test-model|Test Model|Earlier reply|private/);
        return prompt;
      }
      const base = await ask();
      expect(base).toContain(chatGuide.help_usage);
      for (const [view, topic] of Object.entries(chatViewHelp)) {
        const prompt = await ask(view);
        expect(prompt).toBe(
          base.replace(
            chatGuide.help_usage,
            `Current section guidance: ${chatGuide[topic]}\n${chatGuide.help_usage}`,
          ),
        );
      }
      const current = await ask("publish", "help_releases");
      expect(current).toContain(chatGuide.help_releases);
      expect(current).not.toContain(chatGuide.help_usage);
    });

    it("refuses a model omitted because the provider catalog exceeds the snapshot bound", async () => {
      await authorize();
      const levels = Array.from({ length: 16 }, (_, n) => ({
        effort: String(n).padStart(32, "0"),
      }));
      const models = Array.from({ length: 256 }, (_, n) => ({
        slug: n === 0 ? "test-model" : "model-" + n,
        display_name: "Test Model",
        visibility: "list",
        supported_reasoning_levels: levels,
      }));
      provider.mockResolvedValueOnce(Response.json({ models }));
      expect(await command("refresh")).toBe("ok");
      expect(JSON.parse(await readFile(catalog.file, "utf8")).providers).toMatchObject([
        { id: "chatgpt", status: "unavailable", models: [] },
      ]);
      provider.mockClear();
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).not.toHaveBeenCalled();
    });

    it("uses a fresh grant-checked direct call for only the approved intent and exact tool", async () => {
      await authorize();
      provider.mockClear();
      vi.stubEnv("RANGE_CHATGPT_MODEL", "private-trial-model");
      const bodies: string[] = [];
      for (const [intent, tool] of [
        ["help_cache", "help"],
        ["options_models", "options"],
        ["choose_harness", "choose"],
        ["navigate_releases", "navigate"],
        ["navigate_run", "navigate"],
        ["help_cache", "help"],
      ] as const) {
        const request = turn(intent);
        const reply = JSON.stringify({ text: "Earlier reply", tool });
        provider.mockResolvedValueOnce(listing()).mockResolvedValueOnce(completed(reply));
        expect(await text(send(JSON.stringify(request)))).toBe(reply + "\n");
        expect(provider.mock.calls.at(-2)![0]).toBe("https://api.openai.com/v1/models");
        const [url, options] = provider.mock.calls.at(-1)!;
        expect(url).toBe("https://api.openai.com/v1/responses");
        expect(new Headers(options?.headers).get("authorization")).toBe("Bearer private-access");
        const body = options?.body;
        if (typeof body !== "string") throw new Error("Missing inference body");
        bodies.push(body);
        expect(body).not.toContain(request.request_id);
        expect(body).not.toMatch(/Earlier reply|private|one-time|access_token|test-model:/);
        expect(JSON.parse(body)).toEqual({
          model: "test-model",
          input: [{ role: "user", content: expect.stringContaining(intent) }],
          tools: [],
          store: false,
          stream: true,
          text: {
            format: {
              type: "json_schema",
              name: "decision",
              strict: true,
              schema: expect.objectContaining({
                additionalProperties: false,
                required: ["text", "tool"],
                properties: {
                  text: { type: "string", minLength: 1, maxLength: 1800 },
                  tool: { type: "string", const: tool },
                },
              }),
            },
          },
        });
      }
      expect(provider).toHaveBeenCalledTimes(12);
      expect(bodies.at(-1)).toBe(bodies[0]);
    });

    it("discards malformed replies, tool changes, arguments and diagnostics", async () => {
      await authorize();
      const ask = () => command(JSON.stringify(turn()));
      for (const invalid of [
        "private",
        JSON.stringify({ tool: "help", text: " \n " }),
        JSON.stringify({ tool: "navigate", text: "private" }),
        JSON.stringify({ tool: "help", text: "private", arguments: {} }),
        JSON.stringify({ tool: "help", text: "x".repeat(1801) }),
        JSON.stringify({ tool: "help", text: "private\0" }),
      ]) {
        provider.mockResolvedValueOnce(listing()).mockResolvedValueOnce(completed(invalid));
        expect(await ask()).toBe("error");
      }
      const maximum = JSON.stringify({ text: "🌊".repeat(1800), tool: "help" });
      provider.mockResolvedValueOnce(listing()).mockResolvedValueOnce(completed(maximum));
      expect(await ask()).toBe(maximum);
      provider.mockResolvedValueOnce(Response.json({ models: [] }));
      expect(await ask()).toBe("error");
      for (const status of [401, 429, 503]) {
        provider.mockResolvedValueOnce(new Response("private", { status }));
        expect(await ask()).toBe(status === 429 ? "limited" : "error");
      }
    });

    it("bounds requests in a rolling minute and rejects replays across failures and refreshes", async () => {
      await authorize();
      provider.mockClear();
      const clock = vi.spyOn(performance, "now").mockReturnValue(0);
      provider.mockImplementation(async () => new Response("private", { status: 503 }));
      const first = JSON.stringify({
        ...turn(),
        request_id: "00000000-0000-0000-0000-000000000001",
      });
      expect(await command(first)).toBe("error");
      for (let index = 1; index < 12; index++)
        expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(await command(JSON.stringify(turn()))).toBe("limited");
      expect(provider).toHaveBeenCalledTimes(12);
      clock.mockReturnValue(60_000);
      provider.mockResolvedValueOnce(listing());
      expect(await command("refresh")).toBe("ok");
      expect(await command(first)).toBe("error");
      expect(provider).toHaveBeenCalledTimes(13);
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).toHaveBeenCalledTimes(14);
      clock.mockReturnValue(600_000);
      expect(await command(first)).toBe("error");
      expect(provider).toHaveBeenCalledTimes(15);
    });

    it("rejects concurrent turns, aborts on socket loss and discards late results", async () => {
      await authorize();
      provider.mockClear();
      const pending = await pendingChat();
      expect(await command(pending.request)).toBe("error");
      expect(await command(JSON.stringify(turn()))).toBe("limited");
      expect(provider).toHaveBeenCalledTimes(2);
      pending.socket.destroy();
      await expect(pending.reply).rejects.toMatchObject({ code: "ERR_STREAM_PREMATURE_CLOSE" });
      await vi.waitFor(() => expect(pending.signal.aborted).toBe(true));
      pending.finish();
      expect(await command(pending.request)).toBe("error");
      provider.mockResolvedValueOnce(new Response("", { status: 401 }));
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).toHaveBeenCalledTimes(3);
    });

    it("never holds connection management behind a pending response", async () => {
      await authorize();
      const first = await pendingChat();
      expect(await command("connect")).toContain("/connect/");
      expect(first.signal.aborted).toBe(true);
      first.finish();
      expect(await first.reply).toBe("error\n");
      const second = await pendingChat();
      provider.mockResolvedValueOnce(new Response(""));
      expect(await command("disconnect")).toBe("ok");
      expect(second.signal.aborted).toBe(true);
      second.finish();
      expect(await second.reply).toBe("error\n");
      provider.mockClear();
      expect(await command(JSON.stringify(turn()))).toBe("error");
      expect(provider).not.toHaveBeenCalled();
    });

    it("cancels the provider at the host deadline and refuses a late completion", async () => {
      await authorize();
      const deadline = new AbortController();
      const timeout = AbortSignal.timeout.bind(AbortSignal);
      vi.spyOn(AbortSignal, "timeout").mockImplementation((ms) =>
        ms === 12_000 ? deadline.signal : timeout(ms),
      );
      const pending = await pendingChat();
      deadline.abort();
      expect(pending.signal.aborted).toBe(true);
      pending.finish();
      expect(await pending.reply).toBe("error\n");
    });
  });

  it("requires the same browser and exactly one state, rejects denial and invalidates outstanding grants", async () => {
    const step = await start();
    expect((await browser(step.callback)).status).toBe(400);
    const state = step.callback.searchParams.get("state")!;
    step.callback.searchParams.append("state", state);
    expect((await step.complete()).status).toBe(400);
    step.callback.searchParams.set("state", state);
    step.callback.searchParams.set("error", "access_denied");
    expect(await (await step.complete()).text()).toContain("not confirmed");
    expect((await step.complete()).status).toBe(404);
    const later = await start();
    expect(await command("disconnect")).toBe("ok");
    expect((await later.complete()).status).toBe(404);
    expect(provider).not.toHaveBeenCalled();
  });
  it("allows explicit plan consent after an identity-only grant without making a model request", async () => {
    await authorize(false);
    expect(provider).toHaveBeenCalledTimes(2);
    expect(await readFile(catalog.file, "utf8")).toContain('"consent_required"');
    const next = await authorize();
    expect(next.get("client_id")).toBe(clientId);
    expect(next.get("prompt")).toBe("consent");
    expect(await readFile(catalog.file, "utf8")).toContain("test-model");
    expect((await start()).query.has("prompt")).toBe(false);
  });

  it("exposes quota and access failures without leaking stale models or removing disconnect", async () => {
    await authorize();
    for (const [status, label] of [
      [429, "limited"],
      [401, "unavailable"],
    ] as const) {
      provider.mockResolvedValueOnce(new Response("", { status }));
      expect(await command("refresh")).toBe("ok");
      const snapshot = await readFile(catalog.file, "utf8");
      expect(snapshot).toContain(label);
      expect(snapshot).not.toContain("test-model");
    }
    provider.mockResolvedValueOnce(new Response(""));
    expect(await command("disconnect")).toBe("ok");
    expect(await readFile(catalog.file, "utf8")).toContain("sign_in_required");
  });
  it("reuses one browser grant across restarts, direct prompts and both harnesses", async () => {
    await authorize();
    await catalog.close();
    provider.mockResolvedValueOnce(listing());
    catalog = await openCatalog(home);
    const snapshot = JSON.parse(await readFile(catalog.file, "utf8"));
    expect(snapshot.providers).toMatchObject([
      { id: "chatgpt", status: "discovered", models: [{ id: "test-model" }] },
    ]);
    expect(snapshot.harnesses).toMatchObject([
      { id: "ainigma-acp-v2", provider_ids: ["chatgpt"] },
      { id: "codex", provider_ids: ["chatgpt"] },
    ]);
    vi.stubEnv("RANGE_CHATGPT_MODEL", "test-model");
    const { selectProvider } = createHost(policy);
    expect(() => selectProvider("codex")).toThrow("Unknown model provider");
    expect(() => selectProvider("chatgpt", "invalid")).toThrow("Unknown evaluation harness");
    const read = () => accessToken(AbortSignal.timeout(2000));
    expect(await Promise.all([read(), read(), read()])).toEqual(Array(3).fill("private-access"));
    const direct = chatgpt("test-model");
    const acp = selectProvider("chatgpt", "ainigma-acp-v2");
    const codex = selectProvider("chatgpt", "codex");
    expect(acp.harness).toBe("ainigma-acp-v2");
    expect(codex.harness).toBe("codex");
    for (const entry of [direct, acp, codex]) {
      expect(entry.id).toBe("chatgpt:test-model");
      provider.mockResolvedValueOnce(new Response("", { status: 429 }));
      await expect(entry.infer("Test", AbortSignal.timeout(2000))).rejects.toMatchObject({
        code: "PLAN_LIMIT",
      });
      const [url, options] = provider.mock.calls.at(-1)!;
      expect(url).toBe("https://api.openai.com/v1/models");
      expect(new Headers(options?.headers).get("authorization")).toBe("Bearer private-access");
    }
    provider.mockResolvedValueOnce(new Response(""));
    expect(await command("disconnect")).toBe("ok");
    provider.mockClear();
    for (const entry of [direct, acp, codex]) {
      await expect(entry.infer("Test", AbortSignal.timeout(2000))).rejects.toMatchObject({
        code: "PLAN_SIGN_IN",
      });
    }
    expect(provider).not.toHaveBeenCalled();
  });

  it("binds a signed local grant to model discovery and an isolated decision, then revokes it", async () => {
    const original = await authorize();
    const snapshot = await readFile(catalog.file, "utf8");
    expect(snapshot).toContain("test-model");
    expect(snapshot).not.toMatch(/private|access_token|one-time|oaiapp|code_verifier/);
    expect((await stat(catalog.path)).mode & 0o077).toBe(0);
    await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
    expect(stored?.includes("private-refresh")).toBe(true);
    provider.mockResolvedValueOnce(listing()).mockResolvedValueOnce(completed('{"approve":true}'));
    vi.stubEnv("RANGE_CHATGPT_MODEL", "test-model");
    const model = createHost(policy).selectProvider("chatgpt");
    expect(model.id).toBe("chatgpt:test-model");
    const instance = instanceSchema.parse(randomUUID());
    expect(
      await runHarness(
        policy,
        new URL("./fixture-harness.ts", import.meta.url),
        instance,
        { number: 42, amount: 25 },
        model,
        AbortSignal.timeout(5000),
      ),
    ).toEqual({
      decision: { approve: true },
      usage: { input_tokens: 27, output_tokens: 7, tool_calls: 0 },
    });
    const last = provider.mock.calls.at(-1)!;
    expect(new Headers(last[1]?.headers).get("authorization")).toBe("Bearer private-access");
    const body = last[1]?.body;
    if (typeof body !== "string") throw new Error("Missing inference body");
    expect(body).not.toContain("private");
    expect(JSON.parse(body).input).toEqual([
      {
        role: "user",
        content: `https://${instance}.targets.test:55401/\nApprove an invoice of 25?`,
      },
    ]);
    provider.mockResolvedValueOnce(new Response(""));
    expect(await command("disconnect")).toBe("ok");
    expect(stored?.includes("credentials")).toBe(false);
    await expect(stat(legacy)).rejects.toMatchObject({ code: "ENOENT" });
    expect(await readFile(catalog.file, "utf8")).not.toContain("test-model");
    await expect(model.infer("Public decision", AbortSignal.timeout(2000))).rejects.toThrow(
      "Connect ChatGPT",
    );
    const next = await start();
    expect(next.query.get("client_id")).toBe(clientId);
    expect(next.query.get("ext_agent_host_id")).toBe(original.get("ext_agent_host_id"));
  });
  it("removes tokens on uncertain remote revocation and cannot serve stale model lists", async () => {
    await authorize();
    provider.mockResolvedValueOnce(new Response("", { status: 503 }));
    expect(await command("refresh")).toBe("ok");
    expect(await readFile(catalog.file, "utf8")).toContain('"unavailable"');
    provider.mockResolvedValueOnce(new Response("", { status: 400 }));
    expect(await command("disconnect")).toBe("unconfirmed");
    await expect(accessToken(AbortSignal.timeout(1000))).rejects.toThrow();
  });
});
