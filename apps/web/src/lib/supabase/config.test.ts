import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import { getSupabasePublicConfig, getSupabaseServerConfig } from "./config";

afterEach(() => vi.unstubAllEnvs());

describe("Supabase URLs", () => {
  it("keeps the browser URL while using the internal URL for server requests", () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "http://127.0.0.1:8000");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    vi.stubEnv("SUPABASE_INTERNAL_URL", "http://127.0.0.1:54321");

    expect(getSupabasePublicConfig().url).toBe("http://127.0.0.1:8000");
    expect(getSupabaseServerConfig()).toEqual({
      url: "http://127.0.0.1:54321",
      publishableKey: "publishable-test-key",
    });
  });

  it("uses the public URL for the server when no internal URL is configured", () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "https://api.example.test");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    vi.stubEnv("SUPABASE_INTERNAL_URL", "");

    expect(getSupabaseServerConfig().url).toBe("https://api.example.test");
  });
});
