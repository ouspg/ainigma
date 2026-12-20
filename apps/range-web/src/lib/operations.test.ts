import { expect, it } from "vite-plus/test";

import { apiError } from "./operations.ts";

it("explains how to recover from a database storage failure", () => {
  expect(
    apiError(
      { error: { error: "storage_full" }, response: new Response(null, { status: 507 }) },
      "Evaluation unavailable.",
    ),
  ).toBe("The database disk is full. Free space on the database host before retrying.");
});
