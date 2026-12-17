import { describe, expect, it } from "vite-plus/test";
import {
  activityEventSchema,
  redactVisibleText,
  streamEventSchema,
  visibleChunks,
} from "./trace.ts";

const now = new Date().toISOString();
const commonStream = {
  schema_version: 1,
  sequence: 1,
  captured_at: now,
  session_id: "s1",
};

describe("diagnostic trace records", () => {
  it("accepts only coherent stream event shapes", () => {
    expect(streamEventSchema.safeParse({ ...commonStream, kind: "session_start" }).success).toBe(
      true,
    );
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "iteration_start",
        iteration: 0,
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "assistant_message",
        iteration: 0,
        text: "visible model text",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "session_end",
        outcome: "error",
        text: "Model iteration limit reached (12)",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "assistant_thought",
        iteration: 1,
        text: "thinking trace",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "system_message",
        text: "model guidance",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "user_message",
        iteration: 1,
        text: "task prompt",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "tool_call",
        tool_call_id: "tc-1",
        tool_name: "http",
        tool_code: "http",
        text: '{"method":"GET"}',
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "tool_result",
        tool_call_id: "tc-1",
        tool_name: "http",
        tool_code: "http",
        outcome: "success",
        text: "HTTP 200",
      }).success,
    ).toBe(true);
    expect(
      streamEventSchema.safeParse({
        ...commonStream,
        kind: "iteration_end",
        iteration: 2,
        outcome: "error",
        text: "Model inference failed: provider unavailable",
      }).success,
    ).toBe(true);
    for (const invalid of [
      { ...commonStream, kind: "session_start", text: "hidden" },
      { ...commonStream, kind: "session_end", outcome: "http_error" },
      { ...commonStream, kind: "assistant_message" },
      { ...commonStream, kind: "iteration_start" },
      { ...commonStream, kind: "system_message" },
      { ...commonStream, kind: "user_message", text: "prompt", tool_name: "http" },
      { ...commonStream, kind: "tool_call", tool_call_id: "tc-1" },
      {
        ...commonStream,
        kind: "tool_call",
        tool_call_id: "tc-1",
        tool_name: "Bad Name",
        tool_code: "http",
      },
      { ...commonStream, kind: "tool_result", tool_call_id: "tc-1", tool_code: "http" },
      { ...commonStream, kind: "assistant_message", text: "" },
      { ...commonStream, kind: "assistant_message", text: "a".repeat(32769) },
      { ...commonStream, kind: "status", extra: true },
      { ...commonStream, session_id: "S" },
    ]) {
      expect(streamEventSchema.safeParse(invalid).success).toBe(false);
    }
  });

  it("rejects impossible activity combinations and accepts linked attempts", () => {
    const base = {
      schema_version: 1,
      sequence: 1,
      captured_at: now,
      session_id: "s1",
      event_id: "a1",
      phase: "start",
      attempt_id: "t1",
    };
    expect(
      activityEventSchema.safeParse({
        ...base,
        kind: "tool",
        tool_code: "http",
      }).success,
    ).toBe(true);
    expect(
      activityEventSchema.safeParse({
        ...base,
        phase: "end",
        kind: "http",
        method: "GET",
        destination_class: "target",
        status: 200,
        outcome: "success",
        duration_ms: 12,
        request_bytes: 0,
        response_bytes: 42,
        parent_attempt_id: "t1",
      }).success,
    ).toBe(true);
    for (const invalid of [
      { ...base, kind: "tool", tool_code: "http", outcome: "success" },
      { ...base, kind: "http", method: "BAD", destination_class: "target" },
      { ...base, kind: "http", method: "GET", destination_class: "peer" },
      { ...base, phase: "end", kind: "tool", tool_code: "http", outcome: "success" },
      { ...base, kind: "inference" },
      { ...base, kind: "inference", provider: "Bad Provider", model: "m" },
    ]) {
      expect(activityEventSchema.safeParse(invalid).success).toBe(false);
    }
  });

  it("redacts flags, credentials and control characters before streaming", () => {
    const answer = "flag{" + "a".repeat(64) + "}";
    const ticket = "ain1_" + "A".repeat(43);
    const text = `answer ${answer}\nticket ${ticket}\u0000\u0007 end`;
    const cleaned = redactVisibleText(text);
    expect(cleaned).toContain("[redacted]");
    expect(cleaned).not.toContain(answer);
    expect(cleaned).not.toContain(ticket);
    expect(cleaned).not.toContain("\u0000");
    expect(visibleChunks("first\nsecond", 64)).toEqual(["first\nsecond"]);
    const target = "https://" + "a".repeat(32) + ".targets.test:55401";
    expect(redactVisibleText(target)).toBe(target);
  });
});
