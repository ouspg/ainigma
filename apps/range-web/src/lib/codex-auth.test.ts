import { expect, it } from "vite-plus/test";

import { parseCodexAuthInput } from "./codex-auth.ts";

const valid = {
  auth_mode: "chatgpt",
  OPENAI_API_KEY: null,
  tokens: {
    id_token: "header.payload.signature",
    access_token: "header.payload.signature",
    refresh_token: "refresh-token",
    oauth_provenance: {
      issuer: "https://auth.openai.com",
      client_id: "oaiapp_fixture",
    },
    login_owner_id: "login-owner",
    account_id: "account-1",
  },
  last_refresh: "2026-12-15T12:34:56.123456Z",
};

it("accepts a complete Codex auth.json object", () => {
  expect(parseCodexAuthInput(JSON.stringify(valid))).toEqual({ ok: true, auth: valid });
});

it("accepts Codex-managed OAuth client IDs and omits the optional login owner", () => {
  const value = {
    ...valid,
    tokens: {
      ...valid.tokens,
      login_owner_id: null,
      oauth_provenance: {
        issuer: "https://auth.openai.com",
        client_id: "app_EMoamEEZ73f0CkXaXp7hrann",
      },
    },
  };
  expect(parseCodexAuthInput(JSON.stringify(value))).toEqual({ ok: true, auth: value });
});

it("rejects malformed, incomplete or foreign auth JSON without echoing values", () => {
  for (const raw of [
    "{not json",
    JSON.stringify({ ...valid, auth_mode: "apikey" }),
    JSON.stringify({ ...valid, tokens: { ...valid.tokens, refresh_token: "" } }),
    JSON.stringify({
      ...valid,
      tokens: {
        ...valid.tokens,
        oauth_provenance: { issuer: "https://example.test", client_id: "oaiapp_fixture" },
      },
    }),
    JSON.stringify({ ...valid, tokens: { ...valid.tokens, id_token: "not-a-jwt" } }),
    JSON.stringify({ ...valid, last_refresh: "not-a-time" }),
    JSON.stringify({ ...valid, extra: "private-value" }),
  ]) {
    const result = parseCodexAuthInput(raw);
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.error).not.toContain("private-value");
  }
});
