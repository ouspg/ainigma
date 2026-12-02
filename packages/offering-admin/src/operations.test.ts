import { describe, expect, it } from "vite-plus/test";

import { createOfferingOperationsFromRpc } from "./operations.ts";

describe("offering operations", () => {
  it("returns provider user IDs from access request listings", async () => {
    const requests = [
      {
        request_id: "11111111-1111-4111-8111-111111111111",
        offering_key: "security-2026",
        display_name: "Participant One",
        external_user_id: "12345678",
        external_user_handle: "participant-one",
        verified_email: "participant@example.com",
        reason: null,
        status: "pending",
        authorization_status: "preauthorized",
        requested_at: "2026-09-23T10:00:00Z",
        decided_at: null,
        external_access_state: null,
      },
      {
        request_id: "22222222-2222-4222-8222-222222222222",
        offering_key: "security-2026",
        display_name: "Participant Two",
        external_user_id: null,
        external_user_handle: null,
        verified_email: null,
        reason: null,
        status: "pending",
        authorization_status: "unverified",
        requested_at: "2026-09-23T10:00:00Z",
        decided_at: null,
        external_access_state: null,
      },
    ];
    const operations = createOfferingOperationsFromRpc(async () => ({
      data: requests,
      error: null,
    }));

    await expect(
      operations.listAccessRequests("security-fundamentals-security-2026"),
    ).resolves.toEqual(requests);
  });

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
        name: "set_offering_enrollment_mode",
        args: {
          p_offering_route_key: "security-fundamentals-security-2026",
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
      name: "approve_offering_access_requests",
      args: {
        p_offering_route_key: "security-fundamentals-security-2026",
        p_request_ids: ["11111111-1111-4111-8111-111111111111"],
      },
    });
  });
});
