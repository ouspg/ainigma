import { describe, expect, it } from "vite-plus/test";

import type { CliIo } from "../cli-library.ts";
import { bootstrapTaskRequestSchema, type BootstrapTaskRequest } from "../domain/bootstrap-task.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  bootstrapTaskDatabaseUrl,
  bootstrapTaskParameters,
  bootstrapTaskResultSchema,
  type BootstrapTaskDatabase,
  type BootstrapTaskFailure,
  type BootstrapTaskOutcome,
} from "./bootstrap-task.ts";
import { bootstrapTaskReport, runBootstrapTaskCommand } from "./command.ts";

function recordingIo() {
  const out: string[] = [];
  const stderr: string[] = [];
  const io: CliIo = {
    out: (text) => out.push(text),
    err: (text) => stderr.push(text),
  };
  return { io, out: () => out.join(""), err: () => stderr.join("") };
}

const request: BootstrapTaskRequest = bootstrapTaskRequestSchema.parse({
  offeringKey: "test-course-a-live",
  trackKey: "test-course-a",
  taskKey: "buffer-overflow",
  taskVersion: "1.0.0",
  categoryKey: "bootstrap",
  submissionDeadline: "2099-01-01T00:00:00Z",
  sourceCommit: "1".repeat(40),
  sourceDigest: "2".repeat(64),
  sourceArtifactRef: "artifact://course/source.tar.zst",
  expectedReleaseId: null,
});

const command = { kind: "track.publish-bootstrap-task", request } as const;
const outcome: BootstrapTaskOutcome = bootstrapTaskResultSchema.parse({
  track_release_id: "60000000-0000-0000-0000-000000000001",
  published_task_count: 1,
});

function databaseReturning(
  result: Result<BootstrapTaskOutcome, BootstrapTaskFailure>,
  seen: BootstrapTaskRequest[] = [],
): BootstrapTaskDatabase {
  return async (received) => {
    seen.push(received);
    return result;
  };
}

describe("bootstrap task command", () => {
  it("publishes through the narrow database boundary and reports durable identities", async () => {
    const captured = recordingIo();
    const seen: BootstrapTaskRequest[] = [];
    await expect(
      runBootstrapTaskCommand(command, {
        io: captured.io,
        environment: {},
        database: databaseReturning(ok(outcome), seen),
      }),
    ).resolves.toBe(0);
    expect(seen).toEqual([request]);
    expect(JSON.parse(captured.out())).toEqual(bootstrapTaskReport(outcome, command));
    expect(captured.err()).toContain("request_task_generation");
  });

  it("requires the dedicated publisher database URL", async () => {
    const captured = recordingIo();
    await expect(
      runBootstrapTaskCommand(command, {
        io: captured.io,
        environment: {},
        database: undefined,
      }),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("AINIGMA_DATABASE_URL");
  });

  it("reports expected database failures without throwing", async () => {
    const captured = recordingIo();
    await expect(
      runBootstrapTaskCommand(command, {
        io: captured.io,
        environment: {},
        database: databaseReturning(
          err({
            code: "task.contract.conflict",
            message: "The immutable task differs.",
          }),
        ),
      }),
    ).resolves.toBe(1);
    expect(captured.err()).toContain("immutable task differs");
    expect(captured.out()).toBe("");
  });
});

describe("bootstrap task database configuration", () => {
  it("maps every validated request field to its SQL placeholder in order", () => {
    expect(bootstrapTaskParameters(request)).toEqual([
      "test-course-a-live",
      "test-course-a",
      "buffer-overflow",
      "1.0.0",
      "bootstrap",
      "2099-01-01T00:00:00Z",
      "1".repeat(40),
      "2".repeat(64),
      "artifact://course/source.tar.zst",
      null,
    ]);
  });

  it("shares the restricted publisher connection variable", () => {
    expect(bootstrapTaskDatabaseUrl({ AINIGMA_DATABASE_URL: "postgres://publisher" })).toEqual(
      ok("postgres://publisher"),
    );
  });

  it("does not use an administrator database variable", () => {
    expect(bootstrapTaskDatabaseUrl({ DATABASE_URL: "postgres://admin" }).ok).toBe(false);
  });
});
