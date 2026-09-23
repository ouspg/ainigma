import { describe, expect, it } from "vite-plus/test";
import { classifyTypecheckOutput } from "./check-types.mjs";

describe("experimental Astro type-check boundary", () => {
  it("allows only a known diagnostic from Astro's bundled components", () => {
    const result = classifyTypecheckOutput(
      "../../node_modules/astro/components/Font.astro(2,44): error TS2307: Missing module\n",
    );
    expect(result).toEqual({ ignored: [expect.any(String)], unexpected: [] });
  });

  it("keeps local and new upstream diagnostics as failures", () => {
    const result = classifyTypecheckOutput(
      [
        "src/components/Bad.astro(2,1): error TS2307: Missing module",
        "../../node_modules/astro/components/Font.astro(3,44): error TS2307: New issue",
        "../../node_modules/astro/components/Font.astro(2,44): error TS2307: Known issue",
      ].join("\n"),
    );
    expect(result.ignored).toHaveLength(1);
    expect(result.unexpected).toHaveLength(2);
  });
});
