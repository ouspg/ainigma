import { describe, expect, it } from "vite-plus/test";

import { createOfferingOperationsFromRpc } from "./operations.ts";
import { run, type CliIo } from "./cli.ts";

function recordingIo() {
  const out: string[] = [];
  const err: string[] = [];
  const io: CliIo = {
    out: (text) => out.push(text),
    err: (text) => err.push(text),
  };
  return { io, out: () => out.join(""), err: () => err.join("") };
}

describe("offering CLI", () => {
  it("uses generated compiler CLI help", async () => {
    const captured = recordingIo();
    await expect(run(["--help"], captured.io)).resolves.toBe(0);
    expect(captured.out()).toContain("Authenticated course-offering administration CLI.");
    expect(captured.out()).toContain("requests approve");
    expect(captured.out()).toContain("allowlist import");
    expect(captured.out()).toContain("--request-id UUID");
    expect(captured.out()).toContain("--definition KEY");
    expect(captured.err()).toBe("");
  });

  it("parses a command before dispatching it to the shared operations layer", async () => {
    const captured = recordingIo();
    const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
    const operations = createOfferingOperationsFromRpc(async (name, args) => {
      calls.push({ name, args });
      return { data: "allowlist_auto", error: null };
    });

    await expect(
      run(
        [
          "mode",
          "set",
          "--definition",
          "security-fundamentals",
          "--offering",
          "security-2026",
          "--mode",
          "allowlist_auto",
        ],
        captured.io,
        operations,
      ),
    ).resolves.toBe(0);
    expect(calls).toEqual([
      {
        name: "set_offering_enrollment_mode",
        args: {
          p_offering_route_key: "security-fundamentals-security-2026",
          p_enrollment_mode: "allowlist_auto",
        },
      },
    ]);
    expect(captured.out()).toContain('"enrollment_mode": "allowlist_auto"');
    expect(captured.err()).toBe("");
  });

  it("requires an explicit participant request selection mode", async () => {
    const captured = recordingIo();
    await expect(
      run(
        [
          "requests",
          "approve",
          "--definition",
          "security-fundamentals",
          "--offering",
          "security-2026",
        ],
        captured.io,
      ),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("--all");
    expect(captured.err()).toContain("--request-id UUID");
  });

  it("requires the definition and distinguishes identical offering keys", async () => {
    const captured = recordingIo();
    const calls: string[] = [];
    const operations = createOfferingOperationsFromRpc(async (_name, args) => {
      calls.push(args.p_offering_route_key as string);
      return { data: [], error: null };
    });

    await expect(
      run(["requests", "list", "--offering", "autumn-2026"], captured.io, operations),
    ).resolves.toBe(2);
    expect(calls).toEqual([]);

    for (const definition of ["software-hardware-security", "network-security"]) {
      await expect(
        run(
          ["requests", "list", "--definition", definition, "--offering", "autumn-2026"],
          recordingIo().io,
          operations,
        ),
      ).resolves.toBe(0);
    }
    expect(calls).toEqual([
      "software-hardware-security-autumn-2026",
      "network-security-autumn-2026",
    ]);
  });

  it("imports GitHub external user IDs from a JSON file", async () => {
    const captured = recordingIo();
    const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
    const operations = createOfferingOperationsFromRpc(async (name, args) => {
      calls.push({ name, args });
      return {
        data: {
          allowlist_entry_id: "11111111-1111-4111-8111-111111111111",
          offering_key: "security-2026",
          identifier_kind: "external_user_id",
          identifier_issuer: "https://github.com",
          identifier_scheme_version: 1,
          auto_approved_request_ids: [],
          auto_approved_request_count: 0,
          skipped_request_count: 0,
        },
        error: null,
      };
    });
    const readPaths: string[] = [];

    await expect(
      run(
        [
          "allowlist",
          "import",
          "--definition",
          "security-fundamentals",
          "--offering",
          "security-2026",
          "--provider",
          "github",
          "--file",
          "members.json",
        ],
        captured.io,
        operations,
        {},
        async (path) => {
          readPaths.push(path);
          return '[{"external_user_id":"123","external_user_handle":"octocat"},{"external_user_id":"456"}]';
        },
      ),
    ).resolves.toBe(0);

    expect(readPaths).toEqual(["members.json"]);
    expect(calls).toEqual([
      {
        name: "add_offering_roster_allowlist_entry",
        args: {
          p_offering_route_key: "security-fundamentals-security-2026",
          p_identifier_kind: "external_user_id",
          p_identifier_value: "123",
        },
      },
      {
        name: "add_offering_roster_allowlist_entry",
        args: {
          p_offering_route_key: "security-fundamentals-security-2026",
          p_identifier_kind: "external_user_id",
          p_identifier_value: "456",
        },
      },
    ]);
    expect(captured.out()).toContain('"processed_identifier_count": 2');
    expect(captured.err()).toBe("");
  });
});
