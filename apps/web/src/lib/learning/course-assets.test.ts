import { describe, expect, it } from "vite-plus/test";
import { GET as GETAsset } from "../../pages/course-assets/[...path]";
import { GET as GETPreview } from "../../pages/course-file-previews/[...path]";
import {
  courseAssetResponseHeaders,
  courseAssetSourcePath,
  courseFilePreviewResponseHeaders,
  findCourseFilePreview,
  findCourseAsset,
} from "./course-assets";

const samplePath = "software-hardware-security/week-03/src/vuln_progs/overflow.c";
const sampleUrl = `/course-assets/${samplePath}`;

describe("course asset delivery", () => {
  it("resolves only an explicitly generated asset URL", () => {
    const file = findCourseAsset(sampleUrl);
    expect(file?.name).toBe("overflow.c");
    expect(file).not.toHaveProperty("previewHtml");
    expect(file && courseAssetSourcePath(file)).toBe(
      "software-hardware-security/week-03/assets/src/vuln_progs/overflow.c",
    );
    expect(findCourseAsset(`${sampleUrl}/../other.html`)).toBeUndefined();
    expect(findCourseAsset(`/course-assets/${samplePath}?download=1`)).toBeUndefined();
  });

  it("resolves a preview loader without loading other previews", async () => {
    const previewUrl =
      "/course-file-previews/software-hardware-security/week-03/src/vuln_progs/overflow.c";
    const loader = findCourseFilePreview(previewUrl);

    expect(loader).toBeDefined();
    if (!loader) throw new Error("Expected a generated preview loader");
    expect(await loader()).toContain("stackoverflow");
    expect(findCourseFilePreview(`${previewUrl}?download=1`)).toBeUndefined();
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

  it("creates a cacheable HTML response policy for generated previews", () => {
    const headers = courseFilePreviewResponseHeaders(42);
    expect(headers.get("Content-Type")).toBe("text/html; charset=utf-8");
    expect(headers.get("Content-Length")).toBe("42");
    expect(headers.get("Content-Disposition")).toBeNull();
    expect(headers.get("Content-Security-Policy")).toBe("default-src 'none'; sandbox");
    expect(headers.get("X-Content-Type-Options")).toBe("nosniff");
  });

  it("streams a known asset with the application-owned headers", async () => {
    const response = await GETAsset({
      params: { path: samplePath },
      request: new Request(`http://localhost${sampleUrl}`),
    } as unknown as Parameters<typeof GETAsset>[0]);

    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(response.headers.get("Content-Disposition")).toContain("attachment");
    expect(response.headers.get("Content-Security-Policy")).toBe("default-src 'none'; sandbox");
    expect(await response.text()).toContain("strcpy");
  });

  it("returns only the requested generated preview", async () => {
    const path = "software-hardware-security/week-03/src/vuln_progs/overflow.c";
    const response = await GETPreview({
      params: { path },
      request: new Request(`http://localhost/course-file-previews/${path}`),
    } as unknown as Parameters<typeof GETPreview>[0]);

    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("text/html; charset=utf-8");
    expect(await response.text()).toContain("stackoverflow");
  });

  it("does not expose an unlisted or traversal-like URL", async () => {
    const response = await GETAsset({
      params: { path: "software-hardware-security/week-03/../index.html" },
      request: new Request("http://localhost/course-assets/not-a-file"),
    } as unknown as Parameters<typeof GETAsset>[0]);

    expect(response.status).toBe(404);
  });
});
