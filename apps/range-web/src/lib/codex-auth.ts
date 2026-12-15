import type { components } from "@ainigma/range-client";

type CodexAuth = components["schemas"]["CodexAuth"];

const maxInputBytes = 64 * 1024;
const maxAuthBytes = 12 * 1024;
const encoder = new TextEncoder();
const byteLength = (value: string) => encoder.encode(value).length;
const opaque = /^[\x21-\x7e]+$/;
const jwt = /^[\w-]+\.[\w-]+\.[\w-]+$/;
const clientId = /^(?:oaiapp|app)_[A-Za-z0-9_-]+$/;

function object(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function exactKeys(value: Record<string, unknown>, required: string[], optional: string[] = []) {
  const keys = Object.keys(value);
  return (
    required.every((key) => Object.hasOwn(value, key)) &&
    keys.every((key) => required.includes(key) || optional.includes(key))
  );
}

function text(value: unknown, max: number, pattern = opaque) {
  return typeof value === "string" && value.length <= max && pattern.test(value);
}

export type CodexAuthInput = { ok: true; auth: CodexAuth } | { ok: false; error: string };

export function parseCodexAuthInput(raw: string): CodexAuthInput {
  if (byteLength(raw) > maxInputBytes) return { ok: false, error: "The pasted file is too large." };
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return { ok: false, error: "Paste the complete Codex auth.json object." };
  }
  if (
    !object(value) ||
    !exactKeys(value, ["auth_mode", "OPENAI_API_KEY", "tokens", "last_refresh"]) ||
    value["auth_mode"] !== "chatgpt" ||
    !(value["OPENAI_API_KEY"] === null || typeof value["OPENAI_API_KEY"] === "string") ||
    (typeof value["OPENAI_API_KEY"] === "string" && value["OPENAI_API_KEY"].length > 4096)
  )
    return { ok: false, error: "This is not a complete Codex ChatGPT login." };
  const tokens = value["tokens"];
  if (
    !object(tokens) ||
    !exactKeys(
      tokens,
      ["id_token", "access_token", "refresh_token", "oauth_provenance", "account_id"],
      ["login_owner_id"],
    ) ||
    !text(tokens["id_token"], 32_768, jwt) ||
    !text(tokens["access_token"], 32_768, jwt) ||
    !text(tokens["refresh_token"], 32_768) ||
    !text(tokens["account_id"], 255) ||
    (tokens["login_owner_id"] !== undefined &&
      tokens["login_owner_id"] !== null &&
      !text(tokens["login_owner_id"], 255))
  )
    return { ok: false, error: "The Codex login is missing required token fields." };
  const provenance = tokens["oauth_provenance"];
  if (
    !object(provenance) ||
    !exactKeys(provenance, ["issuer", "client_id"]) ||
    provenance["issuer"] !== "https://auth.openai.com" ||
    !text(provenance["client_id"], 256, clientId)
  )
    return { ok: false, error: "The Codex OAuth authority is unsupported." };
  if (
    typeof value["last_refresh"] !== "string" ||
    value["last_refresh"].length > 64 ||
    Number.isNaN(Date.parse(value["last_refresh"]))
  )
    return { ok: false, error: "The Codex login has an invalid refresh time." };
  if (byteLength(JSON.stringify(value)) > maxAuthBytes)
    return { ok: false, error: "The pasted login is too large." };
  return { ok: true, auth: value as CodexAuth };
}
