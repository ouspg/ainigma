import { describe, expect, it } from "vite-plus/test";

import { createOfferingOperationsFromRpc } from "./operations.ts";

describe("offering operations", () => {
  it("calls the enrollment policy RPC with the offering-scoped mode", async () => {
    const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
    const operations = createOfferingOperationsFromRpc(async (name, args) => {
      calls.push({ name, args });
      return { data: "allowlist_auto", error: null };
    });

    await expect(
      operations.setEnrollmentMode("security-fundamentals-security-2026", "allowlist_auto"),
    ).resolves.toBe("allowlist_auto");
    expect(calls).toEqual([
      {
        name: "set_course_enrollment_mode",
        args: {
          p_course_route_key: "security-fundamentals-security-2026",
          p_enrollment_mode: "allowlist_auto",
        },
      },
    ]);
  });

  it("does not silently turn a selected request operation into approve-all", async () => {
    const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
    const operations = createOfferingOperationsFromRpc(async (name, args) => {
      calls.push({ name, args });
      return { data: 1, error: null };
    });

    await operations.approveAccessRequests("security-fundamentals-security-2026", [
      "11111111-1111-4111-8111-111111111111",
    ]);
    expect(calls[0]).toEqual({
      name: "approve_course_access_requests",
      args: {
        p_course_route_key: "security-fundamentals-security-2026",
        p_request_ids: ["11111111-1111-4111-8111-111111111111"],
      },
    });
  });
});
