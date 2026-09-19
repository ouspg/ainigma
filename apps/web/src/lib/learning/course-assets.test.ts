import { describe, expect, it } from "vite-plus/test";
import { GET } from "../../pages/course-assets/[...path]";
import {
  courseAssetResponseHeaders,
  courseAssetSourcePath,
  findCourseAsset,
} from "./course-assets";

const samplePath = "software-hardware-security/week-03/src/vuln_progs/overflow.c";
const sampleUrl = `/course-assets/${samplePath}`;

describe("course asset delivery", () => {
  it("resolves only an explicitly generated asset URL", () => {
    const file = findCourseAsset(sampleUrl);
    expect(file?.name).toBe("overflow.c");
    expect(file && courseAssetSourcePath(file)).toBe(
      "software-hardware-security/week-03/assets/src/vuln_progs/overflow.c",
    );
    expect(findCourseAsset(`${sampleUrl}/../other.html`)).toBeUndefined();
    expect(findCourseAsset(`/course-assets/${samplePath}?download=1`)).toBeUndefined();
  });

  it("creates a download-only response policy and sanitizes filenames", () => {
    const headers = courseAssetResponseHeaders('sample"\r\n.html', 42);
    expect(headers.get("Content-Type")).toBe("application/octet-stream");
    expect(headers.get("Content-Length")).toBe("42");
    expect(headers.get("Content-Security-Policy")).toBe("default-src 'none'; sandbox");
    expect(headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(headers.get("Content-Disposition")).toMatch(/^attachment; filename="sample___\.html"/);
    expect(headers.get("Content-Disposition")).not.toContain("\r");
    expect(headers.get("Content-Disposition")).not.toContain("\n");
  });

  it("streams a known asset with the application-owned headers", async () => {
    const response = await GET({
      params: { path: samplePath },
      request: new Request(`http://localhost${sampleUrl}`),
    } as unknown as Parameters<typeof GET>[0]);

    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(response.headers.get("Content-Disposition")).toContain("attachment");
    expect(response.headers.get("Content-Security-Policy")).toBe("default-src 'none'; sandbox");
    expect(await response.text()).toContain("strcpy");
  });

  it("does not expose an unlisted or traversal-like URL", async () => {
    const response = await GET({
      params: { path: "software-hardware-security/week-03/../index.html" },
      request: new Request("http://localhost/course-assets/not-a-file"),
    } as unknown as Parameters<typeof GET>[0]);

    expect(response.status).toBe(404);
  });
});
