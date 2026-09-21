import { describe, expect, it } from "vite-plus/test";

import { parseFilePath } from "./file-path.ts";

describe("parseFilePath", () => {
  it("accepts a non-empty path unchanged", () => {
    const result = parseFilePath("courses/security.md");
    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.value).toBe("courses/security.md");
    }
  });

  it("rejects an empty path", () => {
    const result = parseFilePath("");
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.message).toBe("The file path is empty.");
    }
  });

  it("rejects a path containing a NUL byte", () => {
    const result = parseFilePath("courses/\0.md");
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.message).toContain("NUL");
    }
  });
});
