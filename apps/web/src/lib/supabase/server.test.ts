import type { APIContext, AstroCookies } from "astro";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  createServerClient: vi.fn(),
  parseCookieHeader: vi.fn(),
}));

vi.mock("@supabase/ssr", () => dependencies);
vi.mock("./config", () => ({
  getSupabaseServerConfig: () => ({
    url: "https://supabase.example.test",
    publishableKey: "test-publishable-key",
  }),
}));

import { initializeRequestPipeline, requestPipelineState } from "../middleware/request-state";
import { resolveAppRoute, routes } from "../routes";
import { applySupabaseResponseHeaders } from "./response-headers";
import { createServerSupabaseClient } from "./server";

interface CookieWrite {
  readonly name: string;
  readonly value: string;
  readonly options: Record<string, unknown>;
}

interface CookieAdapter {
  readonly getAll: () => unknown;
  readonly setAll: (cookies: CookieWrite[], headers: Record<string, string>) => void;
}

let cookieAdapter: CookieAdapter;
const client = { auth: { getClaims: vi.fn() } };

beforeEach(() => {
  vi.clearAllMocks();
  dependencies.parseCookieHeader.mockReturnValue([{ name: "session", value: "old" }]);
  dependencies.createServerClient.mockImplementation(
    (_url: string, _key: string, options: { cookies: CookieAdapter }) => {
      cookieAdapter = options.cookies;
      return client;
    },
  );
});

describe("Supabase SSR response state", () => {
  it("records cookie writes and only the documented cache-safety headers", () => {
    const setCookie = vi.fn();
    const context = {
      cookies: { set: setCookie } as unknown as AstroCookies,
      locals: {},
      request: new Request("https://ainigma.test/", {
        headers: { Cookie: "session=old" },
      }),
    } as APIContext;
    initializeRequestPipeline(context, resolveAppRoute(routes.home.pattern, {}, "GET"));

    expect(createServerSupabaseClient(context)).toBe(client);
    expect(dependencies.createServerClient).toHaveBeenCalledWith(
      "https://supabase.example.test",
      "test-publishable-key",
      expect.any(Object),
    );
    expect(cookieAdapter.getAll()).toEqual([{ name: "session", value: "old" }]);

    cookieAdapter.setAll([{ name: "session", value: "new", options: { httpOnly: true } }], {
      "Cache-Control": "private, no-cache, no-store, must-revalidate, max-age=0",
      Expires: "0",
      Pragma: "no-cache",
      "X-Unrelated": "not-forwarded",
    });

    expect(setCookie).toHaveBeenCalledWith("session", "new", { httpOnly: true });
    const pending = requestPipelineState(context).supabaseResponseHeaders;
    expect(pending.get("Cache-Control")).toContain("no-store");
    expect(pending.get("Expires")).toBe("0");
    expect(pending.get("Pragma")).toBe("no-cache");
    expect(pending.get("X-Unrelated")).toBeNull();
  });

  it("adds refresh headers without weakening an existing no-store policy", () => {
    const pending = new Headers({
      "Cache-Control": "private, no-cache, no-store, must-revalidate, max-age=0",
      Expires: "0",
      Pragma: "no-cache",
    });
    const response = new Response(null, {
      headers: { "Cache-Control": "private, no-store" },
    });

    applySupabaseResponseHeaders(response, pending);

    expect(response.headers.get("Cache-Control")).toBe("private, no-store");
    expect(response.headers.get("Expires")).toBe("0");
    expect(response.headers.get("Pragma")).toBe("no-cache");
  });
});
