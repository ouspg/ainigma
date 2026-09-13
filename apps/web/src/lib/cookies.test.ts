import { describe, expect, it } from "vite-plus/test";
import {
  COOKIE_PATH,
  COOKIE_SAME_SITE,
  COOKIE_SECURE,
  cookieAttributes,
  cookieName,
  readCookie,
} from "./cookies";

function sourceOf(values: Record<string, string>) {
  return {
    get: (name: string) => {
      const value = values[name];
      return value === undefined ? undefined : { value };
    },
  };
}

describe("cookie policy", () => {
  it("prefixes names only in a secure build", () => {
    expect(cookieName("session")).toBe(COOKIE_SECURE ? "__Host-session" : "session");
  });

  it("always writes the full attribute set", () => {
    const attributes = cookieAttributes(60);
    expect(attributes).toContain(`Path=${COOKIE_PATH}`);
    expect(attributes).toContain("Max-Age=60");
    expect(attributes).toContain(`SameSite=${COOKIE_SAME_SITE}`);
    expect(attributes).not.toContain("Domain=");
    expect(attributes.includes("Secure")).toBe(COOKIE_SECURE);
  });

  it("reads only the policy name", () => {
    const plain = sourceOf({ session: "plain" });
    if (COOKIE_SECURE) {
      expect(readCookie(plain, "session")).toBeUndefined();
      expect(readCookie(sourceOf({ "__Host-session": "secure" }), "session")).toBe("secure");
    } else {
      expect(readCookie(plain, "session")).toBe("plain");
      expect(readCookie(sourceOf({ "__Host-session": "secure" }), "session")).toBeUndefined();
    }
    expect(readCookie(sourceOf({}), "session")).toBeUndefined();
  });
});
