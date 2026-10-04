import { describe, expect, it } from "vite-plus/test";
import {
  loadAssignmentProgress,
  setAssignmentBookmark,
  submitAssignmentAnswer,
} from "./assignment-progress";
import { PublicRpcError } from "../supabase/rpc";
import { parseCourseRouteKey } from "../learning/identifiers";

const courseRouteKey = parseCourseRouteKey("test-course-a-local");
const assignmentId = "70000000-0000-4000-8000-000000000001";

const progressRows = [
  {
    assignment_id: assignmentId,
    assignment_key: "packet-triage",
    assignment_version: "1.0.0",
    subpart_key: "unusual-exchange",
    subpart_type: "bookmark",
    required: true,
    weight: 0,
    available_points_numerator: "0",
    available_points_denominator: "1",
    earned_points_numerator: "0",
    earned_points_denominator: "1",
    completed: true,
    completion_source: "verification",
    bookmarked: true,
    effective_deadline: null,
    generation_locked: false,
    progress_status: "in_progress",
    required_subparts_completed: 1,
    required_subparts_total: 2,
    earned_points_total_numerator: "0",
    earned_points_total_denominator: "1",
    available_points_total_numerator: "1",
    available_points_total_denominator: "1",
    required_progress_percent: 50,
  },
  {
    assignment_id: assignmentId,
    assignment_key: "packet-triage",
    assignment_version: "1.0.0",
    subpart_key: "application-protocol",
    subpart_type: "learner_answer",
    required: true,
    weight: 1,
    available_points_numerator: "1",
    available_points_denominator: "1",
    earned_points_numerator: "0",
    earned_points_denominator: "1",
    completed: false,
    completion_source: "verification",
    bookmarked: false,
    effective_deadline: null,
    generation_locked: false,
    progress_status: "in_progress",
    required_subparts_completed: 1,
    required_subparts_total: 2,
    earned_points_total_numerator: "0",
    earned_points_total_denominator: "1",
    available_points_total_numerator: "1",
    available_points_total_denominator: "1",
    required_progress_percent: 50,
  },
];

function fakeSupabase(response: { data: unknown; error: unknown }) {
  const calls: Array<{ name: string; args: unknown }> = [];
  return {
    calls,
    rpc(name: string, args: unknown) {
      calls.push({ name, args });
      return Promise.resolve(response);
    },
  };
}

describe("assignment progress RPC adapter", () => {
  it("maps authoritative progress rows and preserves the RPC arguments", async () => {
    const supabase = fakeSupabase({ data: progressRows, error: null });

    await expect(
      loadAssignmentProgress(supabase as never, courseRouteKey, "packet-triage"),
    ).resolves.toEqual({
      assignmentId,
      assignmentKey: "packet-triage",
      assignmentVersion: "1.0.0",
      completedSteps: ["unusual-exchange"],
      answerSubparts: ["application-protocol"],
      effectiveDeadline: null,
      generationLocked: false,
      status: "in-progress",
    });
    expect(supabase.calls).toEqual([
      {
        name: "get_my_assignment_progress",
        args: {
          p_course_route_key: courseRouteKey,
          p_assignment_key: "packet-triage",
        },
      },
    ]);
  });

  it("rejects progress values outside the generated database enum contract", async () => {
    const supabase = fakeSupabase({
      data: [{ ...progressRows[0], completion_source: "unexpected" }],
      error: null,
    });

    await expect(
      loadAssignmentProgress(supabase as never, courseRouteKey, "packet-triage"),
    ).rejects.toThrow();
  });

  it("rejects progress for a different assignment key", async () => {
    const supabase = fakeSupabase({ data: progressRows, error: null });
    await expect(
      loadAssignmentProgress(supabase as never, courseRouteKey, "another-assignment"),
    ).rejects.toThrow("inconsistent progress rows");
  });

  it("rejects inconsistent generation locks across progress rows", async () => {
    const supabase = fakeSupabase({
      data: [progressRows[0], { ...progressRows[1], generation_locked: true }],
      error: null,
    });
    await expect(
      loadAssignmentProgress(supabase as never, courseRouteKey, "packet-triage"),
    ).rejects.toThrow("inconsistent progress rows");
  });

  it("maps completed assignment progress and its generation lock", async () => {
    const supabase = fakeSupabase({
      data: progressRows.map((row) => ({
        ...row,
        completed: true,
        generation_locked: true,
        progress_status: "completed",
      })),
      error: null,
    });
    await expect(
      loadAssignmentProgress(supabase as never, courseRouteKey, "packet-triage"),
    ).resolves.toMatchObject({
      status: "completed",
      generationLocked: true,
      completedSteps: ["unusual-exchange", "application-protocol"],
    });
  });

  it("maps a successful submission and sends its idempotency key", async () => {
    const supabase = fakeSupabase({
      data: [
        {
          submission_id: "71000000-0000-4000-8000-000000000001",
          assignment_id: assignmentId,
          subpart_key: "application-protocol",
          verdict: "correct",
          points_awarded_numerator: "1",
          points_awarded_denominator: "3",
          attempt_number: 1,
          generation_id: "72000000-0000-4000-8000-000000000001",
          submitted_at: "2026-09-17T12:00:00.000Z",
        },
      ],
      error: null,
    });

    await expect(
      submitAssignmentAnswer(supabase as never, {
        assignmentId,
        answer: "dns",
        idempotencyKey: "challenge-test-0001",
        subpartKey: "application-protocol",
      }),
    ).resolves.toMatchObject({
      verdict: "correct",
      pointsAwarded: { numerator: "1", denominator: "3" },
    });
    expect(supabase.calls[0]).toEqual({
      name: "submit_assignment_answer",
      args: {
        p_assignment_id: assignmentId,
        p_answer: "dns",
        p_idempotency_key: "challenge-test-0001",
        p_subpart_key: "application-protocol",
      },
    });
  });

  it("accepts a manual answer submitted for review", async () => {
    const supabase = fakeSupabase({
      data: [
        {
          submission_id: "71000000-0000-4000-8000-000000000002",
          assignment_id: assignmentId,
          subpart_key: "written-response",
          verdict: "submitted_for_review",
          points_awarded_numerator: "0",
          points_awarded_denominator: "1",
          attempt_number: 1,
          generation_id: "72000000-0000-4000-8000-000000000002",
          submitted_at: "2026-09-18T12:00:00.000Z",
        },
      ],
      error: null,
    });

    await expect(
      submitAssignmentAnswer(supabase as never, {
        assignmentId,
        answer: "My written explanation",
        idempotencyKey: "manual-answer-0001",
        subpartKey: "written-response",
      }),
    ).resolves.toMatchObject({
      verdict: "submitted_for_review",
      pointsAwarded: { numerator: "0", denominator: "1" },
    });
  });

  it("surfaces RPC failures without inventing local progress", async () => {
    const supabase = fakeSupabase({
      data: null,
      error: { code: "PT503", message: "submission_fingerprint_unavailable" },
    });

    await expect(
      setAssignmentBookmark(supabase as never, {
        courseRouteKey,
        assignmentKey: "packet-triage",
        assignmentVersion: "1.0.0",
        subpartKey: "unusual-exchange",
        completed: true,
      }),
    ).rejects.toBeInstanceOf(PublicRpcError);
  });
});
