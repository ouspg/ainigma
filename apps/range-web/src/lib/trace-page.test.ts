import { describe, expect, it } from "vite-plus/test";
import { readBatch, TraceHistory } from "./trace-page.ts";
import type { StreamEvent, ActivityEvent } from "./run-trace.ts";

function events(first: number, size: number): StreamEvent[] {
  return Array.from({ length: size }, (_, i) => ({
    schema_version: 1,
    sequence: first + i,
    kind: "assistant_message",
    iteration: first + i,
    session_id: "one",
    captured_at: "2026-03-01T10:00:00Z",
    text: "segment " + (first + i),
  }));
}

describe("following recorded traces", () => {
  it("continues across short pages, tolerates sparse sequences and confirms the tail once", async () => {
    const calls: number[] = [];
    const batch = await readBatch(0, undefined, async (after) => {
      calls.push(after);
      const rows = after === 0 ? events(4, 2) : after === 5 ? events(90, 5) : [];
      return { events: rows, next_after: rows.at(-1)?.sequence ?? null };
    });
    expect(calls).toEqual([0, 5, 94]);
    expect(batch?.events.map((e) => e.sequence)).toEqual([4, 5, 90, 91, 92, 93, 94]);
    expect(batch?.more).toBe(false);
  });
  it("holds the same entries and cumulative counts over 15,200 events without refetching old data", async () => {
    const trace = new TraceHistory();
    let last = 0;
    let requests = 0;
    do {
      const data = await readBatch(trace.cursor.stream, undefined, async (after) => {
        expect(after).toBe(last);
        requests++;
        const rows = events(after + 1, after < 15200 ? 100 : 0);
        last += rows.length;
        return { events: rows, next_after: rows.at(-1)?.sequence ?? null };
      });
      expect(data?.events.length).toBeLessThanOrEqual(400);
      trace.append(data!.events, [], data!.size);
      expect(trace.conversation.length).toBe(last);
      expect(trace.conversation[0]?.text).toBe("segment 1");
      if (!data!.more) break;
    } while (requests < 200);
    expect(requests).toBe(153);
    expect(trace.cursor).toEqual({ stream: 15200, telemetry: 0 });
    expect(trace.conversation.at(-1)?.text).toBe("segment 15200");
    expect(trace.full).toBe(false);
  });
  it("joins message fragments across batches and keeps separate sessions and phases distinct", () => {
    const history = new TraceHistory();
    const first = events(1, 1)[0]!;
    const start: ActivityEvent = {
      schema_version: 1,
      session_id: "one",
      sequence: 1,
      captured_at: first.captured_at,
      attempt_id: "tool",
      event_id: "first",
      kind: "tool",
      phase: "start",
      tool_code: "file",
    };
    history.append([first], [start], 200);
    const previous = history.activity;
    history.append(
      [
        { ...first, sequence: 2, text: " continued" },
        { ...first, sequence: 3, session_id: "two" },
      ],
      [{ ...start, sequence: 2, phase: "end", event_id: "last", outcome: "success" }],
      300,
    );
    expect(history.conversation.map((e) => e.text)).toEqual(["segment 1 continued", "segment 1"]);
    expect(history.activity).toHaveLength(1);
    expect(history.activity[0]?.phase).toBe("Start → End");
    expect(previous[0]?.phase).toBe("Start only");
    const stable = history.conversation;
    history.append([], [], 0);
    expect(history.conversation).toBe(stable);
  });
  it("never advances past a failed page and never trusts a contradictory cursor", async () => {
    const skipped = await readBatch(0, undefined, async (after) =>
      after ? undefined : { events: events(1, 2) },
    );
    expect(skipped).toBeUndefined();
    for (const invalid of [
      events(0, 1),
      events(-1, 1),
      events(1.5, 2),
      [...events(2, 1), ...events(2, 1)],
      events(7, 2).reverse(),
      events(1, 101),
    ]) {
      await expect(readBatch(0, undefined, async () => ({ events: invalid }))).rejects.toThrow();
    }
    await expect(readBatch(4, undefined, async () => ({ events: events(4, 1) }))).rejects.toThrow();
    await expect(
      readBatch(0, undefined, async () => ({ events: events(1, 2), next_after: 10 })),
    ).rejects.toThrow();
  });
  it("keeps a full section fixed while later records arrive and resumes at its exclusive cursor", async () => {
    const history = new TraceHistory();
    history.append(events(1, 4), [], 32 * 1024 * 1024);
    expect(history.full).toBe(true);
    const all = events(1, 10);
    const fetch = async (after: number) => ({ events: all.filter((e) => e.sequence > after) });
    const prior = await readBatch(0, history.cursor.stream, fetch);
    expect(prior?.events).toEqual(history.stream);
    expect(prior?.more).toBe(false);
    const next = new TraceHistory(history.cursor);
    const batch = await readBatch(next.cursor.stream, undefined, fetch);
    expect(batch?.events).toEqual(events(5, 6));
    expect(next.cursor.stream).toBe(4);
  });
});
