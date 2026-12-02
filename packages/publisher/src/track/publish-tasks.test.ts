import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";

import { runCliProgram } from "../cli-library.ts";
import { publishTasksRequestSchema } from "../domain/publish-tasks.ts";
import { ok } from "../domain/result.ts";
import { program } from "../program.ts";
import { parseTaskContract } from "./task-contract.ts";
import { bootstrapTaskResultSchema } from "./bootstrap-task.ts";
import {
  publishTasksParameters,
  publishTasksStatement,
  runPublishTasksCommand,
} from "./publish-tasks.ts";

const contractFile = fileURLToPath(
  new URL("../../../../tracks/software-hardware-security/track.toml", import.meta.url),
);
const contract = parseTaskContract(readFileSync(contractFile, "utf8"));
if (!contract.ok) throw new Error(contract.error.message);
const request = publishTasksRequestSchema.parse({
  contractFile,
  offeringKey: "autumn-2026",
  sourceCommit: "a".repeat(40),
  sourceDigest: "b".repeat(64),
  sourceArtifactRef: "artifact://software-hardware-security/source.tar.zst",
  expectedReleaseId: null,
  submissionDeadline: null,
});

describe("track publish-tasks", () => {
  it("parses the generic CLI command without a task-key switch", () => {
    const command = runCliProgram(
      program,
      [
        "track",
        "publish-tasks",
        "--contract",
        contractFile,
        "--offering",
        "autumn-2026",
        "--source-commit",
        "a".repeat(40),
        "--source-digest",
        "b".repeat(64),
        "--source-ref",
        "artifact://software-hardware-security/source.tar.zst",
      ],
      { out: () => undefined, err: () => undefined },
    );
    expect(command).toEqual({ kind: "track.publish-tasks", request });
  });

  it("sends one atomic release statement containing all generated verifier contracts", () => {
    expect(publishTasksStatement).toContain("private.register_track_release");
    expect(publishTasksStatement).toContain("private.publish_task_release");
    // The statement carries exactly what the parser derived from the contract.
    const parameters = publishTasksParameters(request, contract.value);
    expect(parameters.slice(0, 5)).toEqual([
      contract.value.trackKey,
      request.sourceCommit,
      request.sourceDigest,
      request.sourceArtifactRef,
      request.offeringKey,
    ]);
    expect(parameters[6]).toBeNull();
    expect(JSON.parse(parameters[5] as string)).toEqual(contract.value.tasks);
  });

  it("accepts an idempotent retry with zero newly inserted offering tasks", async () => {
    const out: string[] = [];
    const err: string[] = [];
    const status = await runPublishTasksCommand(
      { kind: "track.publish-tasks", request },
      {
        io: { out: (value) => out.push(value), err: (value) => err.push(value) },
        environment: {},
        database: async (received, parsed) => {
          expect(received).toEqual(request);
          expect(parsed.tasks).toEqual(contract.value.tasks);
          return ok(
            bootstrapTaskResultSchema.parse({
              track_release_id: "60000000-0000-0000-0000-000000000001",
              published_task_count: 0,
            }),
          );
        },
      },
    );
    expect(status).toBe(0);
    expect(err).toEqual([]);
    expect(JSON.parse(out.join("") as string)).toMatchObject({
      task_count: contract.value.tasks.length,
      newly_published_task_count: 0,
    });
  });
});
