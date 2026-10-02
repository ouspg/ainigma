import { beforeEach, describe, expect, it } from "vite-plus/test";
import {
  clearPublicCourseCatalogCacheForTests,
  loadPublicCourseCatalog,
  shouldUsePublicCourseCatalogCache,
} from "./course-catalog-cache";

const courseResponse = [
  {
    offering_key: "security-fundamentals-2026-spring",
    course_definition_key: "security-fundamentals",
    course_definition_release_id: "60000000-0000-0000-0000-000000000001",
    code: "SEC101",
    enrollment_mode: "approval_required",
    starts_at: null,
    ends_at: null,
    external_url: null,
  },
];

function fakeSupabase(responses: Array<{ data?: unknown; error?: unknown }>) {
  return {
    rpc: () => {
      const response = responses.shift();
      if (!response) throw new Error("Unexpected RPC call");
      return Promise.resolve({ data: response.data, error: response.error });
    },
  };
}

function requestWithCookie(cookie: string | null): Request {
  const init = cookie ? { headers: { Cookie: cookie } } : undefined;
  return new Request("https://ainigma.test/courses/security-fundamentals-2026-spring/", init);
}

describe("public course catalog cache", () => {
  beforeEach(() => {
    clearPublicCourseCatalogCacheForTests();
  });

  it("reuses a successful public catalog load within the TTL", async () => {
    let now = 1_000;
    const supabase = fakeSupabase([{ data: courseResponse }]);

    const first = await loadPublicCourseCatalog(supabase as never, {
      now: () => now,
      ttlMs: 1_000,
    });
    now = 1_500;
    const second = await loadPublicCourseCatalog(supabase as never, {
      now: () => now,
      ttlMs: 1_000,
    });

    expect(first).toEqual(second);
    expect(second[0]?.offeringKey).toBe("security-fundamentals-2026-spring");
  });

  it("refreshes the public catalog after the TTL expires", async () => {
    let now = 1_000;
    const supabase = fakeSupabase([
      { data: courseResponse },
      {
        data: [
          {
            ...courseResponse[0],
            offering_key: "security-fundamentals-2026-autumn",
          },
        ],
      },
    ]);

    await loadPublicCourseCatalog(supabase as never, { now: () => now, ttlMs: 1_000 });
    now = 2_001;
    const refreshed = await loadPublicCourseCatalog(supabase as never, {
      now: () => now,
      ttlMs: 1_000,
    });

    expect(refreshed[0]?.offeringKey).toBe("security-fundamentals-2026-autumn");
  });

  it("does not cache failed public catalog loads", async () => {
    const supabase = fakeSupabase([
      { error: new Error("temporary outage") },
      { data: courseResponse },
    ]);

    await expect(loadPublicCourseCatalog(supabase as never)).rejects.toThrow(
      "Unable to load the published course catalog.",
    );
    await expect(loadPublicCourseCatalog(supabase as never)).resolves.toHaveLength(1);
  });

  it("shares an in-flight public catalog load", async () => {
    let resolveRpc: (value: { data: unknown; error: null }) => void = () => {};
    let callCount = 0;
    const supabase = {
      rpc: () => {
        callCount += 1;
        return new Promise((resolve) => {
          resolveRpc = resolve;
        });
      },
    };

    const first = loadPublicCourseCatalog(supabase as never);
    const second = loadPublicCourseCatalog(supabase as never);
    resolveRpc({ data: courseResponse, error: null });

    await expect(Promise.all([first, second])).resolves.toEqual([
      [
        expect.objectContaining({
          offeringKey: "security-fundamentals-2026-spring",
        }),
      ],
      [
        expect.objectContaining({
          offeringKey: "security-fundamentals-2026-spring",
        }),
      ],
    ]);
    expect(callCount).toBe(1);
  });

  it("returns copies so caller mutations do not change the cached catalog", async () => {
    const supabase = fakeSupabase([{ data: courseResponse }]);
    const first = await loadPublicCourseCatalog(supabase as never);
    first[0]!.courseDefinitionReleaseId = null;

    const second = await loadPublicCourseCatalog(supabase as never);

    expect(second[0]?.courseDefinitionReleaseId).toBe(
      courseResponse[0]?.course_definition_release_id,
    );
  });

  it("is used only for requests without user or Supabase auth cookies", () => {
    expect(shouldUsePublicCourseCatalogCache(requestWithCookie(null), undefined)).toBe(true);
    expect(
      shouldUsePublicCourseCatalogCache(
        requestWithCookie("ainigma-appearance=academic.dark"),
        undefined,
      ),
    ).toBe(true);
    expect(shouldUsePublicCourseCatalogCache(requestWithCookie(null), "user-123")).toBe(false);
    expect(
      shouldUsePublicCourseCatalogCache(
        requestWithCookie("sb-project-ref-auth-token=value"),
        undefined,
      ),
    ).toBe(false);
    expect(
      shouldUsePublicCourseCatalogCache(
        requestWithCookie("sb-project-ref-auth-token.0=value; sb-project-ref-auth-token.1=value"),
        undefined,
      ),
    ).toBe(false);
  });
});
