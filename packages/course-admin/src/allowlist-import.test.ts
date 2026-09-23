import { describe, expect, it } from "vite-plus/test";

import { githubAllowlistImportAdapter, importAllowlistJson } from "./allowlist-import.ts";

describe("GitHub allowlist import adapter", () => {
  it("extracts unique external user IDs and ignores other object fields", () => {
    expect(
      githubAllowlistImportAdapter.parse([
        { external_user_id: "123", external_user_handle: "octocat" },
        { external_user_id: " 456 ", arbitrary: { nested: true } },
        { external_user_id: "123", external_user_handle: "renamed" },
      ]),
    ).toEqual([
      { identifierKind: "external_user_id", identifierValue: "123" },
      { identifierKind: "external_user_id", identifierValue: "456" },
    ]);
  });

  it("rejects malformed rows instead of silently skipping them", () => {
    expect(() =>
      githubAllowlistImportAdapter.parse([
        { external_user_id: "123" },
        { external_user_handle: "missing-id" },
      ]),
    ).toThrow("Invalid github allowlist import");
    expect(() => githubAllowlistImportAdapter.parse({ external_user_id: "123" })).toThrow(
      "Invalid github allowlist import",
    );
    expect(() => githubAllowlistImportAdapter.parse([{ external_user_id: 123 }])).toThrow(
      "Invalid github allowlist import",
    );
  });
});

describe("JSON allowlist import", () => {
  it("validates the full file before making any allowlist writes", async () => {
    const writes: string[] = [];
    const operations = {
      async addAllowlistEntry(
        _offeringKey: string,
        _identifierKind: "external_user_id",
        identifierValue: string,
      ) {
        writes.push(identifierValue);
        throw new Error("unexpected write");
      },
    };

    await expect(
      importAllowlistJson(
        operations,
        "security-fundamentals-security-2026",
        githubAllowlistImportAdapter,
        '[{"external_user_id":"123"},{"external_user_handle":"missing-id"}]',
      ),
    ).rejects.toThrow("Invalid github allowlist import");
    expect(writes).toEqual([]);
  });

  it("writes each unique ID through the existing allowlist operation", async () => {
    const writes: Array<{
      offeringKey: string;
      identifierKind: string;
      identifierValue: string;
    }> = [];
    const operations = {
      async addAllowlistEntry(
        offeringKey: string,
        identifierKind: "external_user_id",
        identifierValue: string,
      ) {
        writes.push({ offeringKey, identifierKind, identifierValue });
        return {
          allowlist_entry_id: "11111111-1111-4111-8111-111111111111",
          offering_key: offeringKey,
          identifier_kind: identifierKind,
          identifier_issuer: "https://github.com",
          identifier_scheme_version: 1,
          auto_approved_request_ids: [],
          auto_approved_request_count: identifierValue === "123" ? 1 : 0,
          skipped_request_count: identifierValue === "456" ? 1 : 0,
        };
      },
    };

    await expect(
      importAllowlistJson(
        operations,
        "security-fundamentals-security-2026",
        githubAllowlistImportAdapter,
        '[{"external_user_id":"123"},{"external_user_id":"456"},{"external_user_id":"123"}]',
      ),
    ).resolves.toEqual({
      provider: "github",
      processed_identifier_count: 2,
      auto_approved_request_count: 1,
      skipped_request_count: 1,
    });
    expect(writes).toEqual([
      {
        offeringKey: "security-fundamentals-security-2026",
        identifierKind: "external_user_id",
        identifierValue: "123",
      },
      {
        offeringKey: "security-fundamentals-security-2026",
        identifierKind: "external_user_id",
        identifierValue: "456",
      },
    ]);
  });

  it("reports invalid JSON without making any allowlist writes", async () => {
    const operations = {
      async addAllowlistEntry() {
        throw new Error("unexpected write");
      },
    };

    await expect(
      importAllowlistJson(
        operations,
        "security-fundamentals-security-2026",
        githubAllowlistImportAdapter,
        "not-json",
      ),
    ).rejects.toThrow("Allowlist import file is not valid JSON");
  });
});
