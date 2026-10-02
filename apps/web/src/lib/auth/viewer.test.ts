import { AuthApiError, type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { describe, expect, it, vi } from "vite-plus/test";
import { loadVerifiedUserId } from "./viewer";

function client(getClaims: ReturnType<typeof vi.fn>) {
  return { auth: { getClaims } } as unknown as SupabaseClient<Database>;
}

describe("verified request identity", () => {
  it("uses verified claims for the subject", async () => {
    const getClaims = vi
      .fn()
      .mockResolvedValue({ data: { claims: { sub: "verified-user" } }, error: null });
    await expect(loadVerifiedUserId(client(getClaims))).resolves.toBe("verified-user");
    expect(getClaims).toHaveBeenCalledOnce();
  });

  it("fails closed for absent or malformed subjects", async () => {
    for (const claims of [null, {}, { sub: "" }, { sub: 42 }]) {
      await expect(
        loadVerifiedUserId(client(vi.fn().mockResolvedValue({ data: { claims }, error: null }))),
      ).resolves.toBeNull();
    }
  });

  it("treats an invalid token as anonymous", async () => {
    const error = new AuthApiError("Invalid token", 401, "bad_jwt");
    await expect(
      loadVerifiedUserId(client(vi.fn().mockResolvedValue({ data: null, error }))),
    ).resolves.toBeNull();
  });

  it("distinguishes service failures from invalid sessions", async () => {
    const error = new AuthApiError("Unavailable", 503, "unexpected_failure");
    await expect(
      loadVerifiedUserId(client(vi.fn().mockResolvedValue({ data: null, error }))),
    ).rejects.toMatchObject({ name: "AuthVerificationUnavailableError", cause: error });
    const transport = new Error("Transport failed");
    await expect(
      loadVerifiedUserId(client(vi.fn().mockRejectedValue(transport))),
    ).rejects.toMatchObject({ cause: transport });
  });
});
