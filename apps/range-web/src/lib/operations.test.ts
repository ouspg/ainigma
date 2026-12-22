import { expect, it } from "vite-plus/test";

import { apiError } from "./operations.ts";

it("distinguishes model provider failures from Range sessions and missing profiles", () => {
  const response = new Response(null, { status: 502 });
  const missing = "Endpoint not found.";
  const rejected = apiError(
    { error: { error: "authentication_rejected", provider_status: 401 }, response },
    missing,
  );
  expect(rejected).toContain("Model provider (HTTP 401)");
  expect(rejected).toContain("organization");
  expect(rejected).not.toMatch(/invalid|session/i);
  expect(
    apiError({ error: { error: "invalid_api_key", provider_status: 401 }, response }, missing),
  ).toContain("API key as invalid");
  expect(
    apiError(
      { error: { error: "resource_not_found", provider_status: 404 }, response },
      missing,
      "discovery",
    ),
  ).toContain("/models");
  expect(
    apiError({ error: { error: "model_not_found", provider_status: 404 }, response }, missing),
  ).toContain("cannot access");
  expect(
    apiError(
      { error: { error: "not_found" }, response: new Response(null, { status: 404 }) },
      missing,
    ),
  ).toBe(missing);
  expect(
    apiError(
      { error: { error: "unauthorized" }, response: new Response(null, { status: 401 }) },
      missing,
    ),
  ).toContain("session");
});

it("does not suggest short retries for billing issues or ambiguous 429 responses", () => {
  const response = new Response(null, { status: 502 });
  for (const error of [
    "limit_reached",
    "insufficient_quota",
    "project_spend_limit_exceeded",
  ] as const) {
    expect(apiError({ error: { error, provider_status: 429 }, response }, "")).not.toMatch(
      /retry|try again/i,
    );
  }
  expect(
    apiError(
      { error: { error: "slow_down", provider_status: 429, retry_after_seconds: 5 }, response },
      "",
    ),
  ).toContain("Wait at least 5 seconds");
});

it("adds plain-text provider details only for operator discovery and chat feedback", () => {
  const response = new Response(null, { status: 502 });
  const result = {
    error: {
      error: "bad_request",
      provider_status: 400,
      diagnostic: { message: "<strong>Changing this setting is required</strong>" },
    },
    response,
  } as const;
  const summary = apiError(result, "");
  expect(summary).not.toContain("Changing this setting");
  for (const operation of ["discovery", "completion"] as const) {
    expect(apiError(result, "", operation)).toBe(
      summary +
        "\nProvider diagnostic\nMessage · <strong>Changing this setting is required</strong>",
    );
    expect(apiError({ ...result, error: { ...result.error, diagnostic: {} } }, "", operation)).toBe(
      summary,
    );
  }
});

it("explains how to recover from a database storage failure", () => {
  expect(
    apiError(
      { error: { error: "storage_full" }, response: new Response(null, { status: 507 }) },
      "Evaluation unavailable.",
    ),
  ).toBe("The database disk is full. Free space on the database host before retrying.");
});
