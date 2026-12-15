import { expect, it } from "vite-plus/test";

import { isCatalogContinueUrl } from "./catalog-connection.ts";

it("accepts only a canonical one-time URL for the local ChatGPT connection helper", () => {
  const path = `/connect/${"ab".repeat(32)}`;
  const valid = `http://127.0.0.1:55320${path}`;
  expect(isCatalogContinueUrl(valid)).toBe(true);
  for (const value of [
    null,
    `https://127.0.0.1:55320${path}`,
    `http://localhost:55320${path}`,
    `http://127.0.0.1.invalid:55320${path}`,
    `http://127.0.0.1:55320@evil.invalid${path}`,
    `http://example.invalid@127.0.0.1:55320${path}`,
    `http://127.0.0.1:0${path}`,
    `http://127.0.0.1:65536${path}`,
    `http://127.0.0.1${path}`,
    `http://127.0.0.1:55320${path.toUpperCase()}`,
    `${valid}/`,
    `${valid}?next=elsewhere`,
    `${valid}#elsewhere`,
    `${valid}\n`,
  ]) {
    expect(isCatalogContinueUrl(value)).toBe(false);
  }
});
