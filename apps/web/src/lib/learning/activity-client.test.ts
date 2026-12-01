import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import {
  clearActivityFeed,
  loadActivityFeed,
  loadActivityRealtimeSession,
} from "./activity-client";

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("participant activity browser API", () => {
  it("validates activity events returned by the same-origin endpoint", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse({
          activity: [
            {
              eventId: 42,
              offeringKey: "test-course-a-local",
              courseDefinitionKey: "test-course-a",
              assignmentId: "90000000-0000-4000-8000-000000000001",
              assignmentKey: "investigation-flag",
              kind: "artifact_ready",
              occurredAt: "2026-09-18T11:55:00+00:00",
              isCleared: false,
            },
            {
              eventId: 43,
              offeringKey: "test-course-a-local",
              courseDefinitionKey: "test-course-a",
              assignmentId: null,
              assignmentKey: null,
              kind: "repository_ready",
              occurredAt: "2026-09-18T11:56:00+00:00",
              isCleared: false,
            },
            {
              eventId: 44,
              offeringKey: "test-course-a-local",
              courseDefinitionKey: "test-course-a",
              assignmentId: null,
              assignmentKey: null,
              kind: "offering_access_granted",
              occurredAt: "2026-09-18T11:57:00+00:00",
              isCleared: false,
            },
            {
              eventId: 45,
              offeringKey: "test-course-a-local",
              courseDefinitionKey: "test-course-a",
              assignmentId: "90000000-0000-4000-8000-000000000001",
              assignmentKey: "investigation-flag",
              kind: "assignment_completed",
              occurredAt: "2026-09-18T11:58:00+00:00",
              isCleared: false,
            },
          ],
        }),
      ),
    );

    await expect(loadActivityFeed()).resolves.toMatchObject({
      status: "ok",
      value: [
        { eventId: 42, kind: "artifact_ready", isCleared: false },
        { eventId: 43, kind: "repository_ready", isCleared: false },
        { eventId: 44, kind: "offering_access_granted", isCleared: false },
        { eventId: 45, kind: "assignment_completed", isCleared: false },
      ],
    });
  });

  it("rejects malformed endpoint data", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(jsonResponse({ activity: [{ eventId: "42" }] })),
    );

    await expect(loadActivityFeed()).resolves.toEqual({ status: "unavailable" });
  });

  it("posts a bounded clear cursor and validates the response", async () => {
    const fetch = vi.fn().mockResolvedValue(jsonResponse({ clearedThroughEventId: 42 }));
    vi.stubGlobal("fetch", fetch);

    await expect(clearActivityFeed(42)).resolves.toEqual({ status: "ok", value: 42 });
    expect(fetch).toHaveBeenCalledWith(
      "/api/activity/clear",
      expect.objectContaining({ method: "POST", body: '{"eventId":42}' }),
    );
  });

  it("accepts only a private user-topic Realtime session", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse({
          accessToken: "header.payload.signature",
          expiresAt: 2_000_000_000,
          publishableKey: "publishable-key",
          realtimeUrl: "https://example.supabase.co/realtime/v1",
          topic: "user:50000000-0000-0000-0000-000000000001",
        }),
      ),
    );

    await expect(loadActivityRealtimeSession()).resolves.toMatchObject({
      status: "ok",
      value: { topic: "user:50000000-0000-0000-0000-000000000001" },
    });
  });

  it("refuses a Realtime session for another channel or a non-HTTP endpoint", async () => {
    const session = {
      accessToken: "header.payload.signature",
      expiresAt: 2_000_000_000,
      publishableKey: "publishable-key",
      realtimeUrl: "https://example.supabase.co/realtime/v1",
      topic: "user:50000000-0000-0000-0000-000000000001",
    };
    for (const invalid of [
      { ...session, topic: "public:announcements" },
      { ...session, realtimeUrl: "javascript:alert(1)" },
    ]) {
      vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(invalid)));
      await expect(loadActivityRealtimeSession()).resolves.toEqual({ status: "unavailable" });
    }
  });
});
