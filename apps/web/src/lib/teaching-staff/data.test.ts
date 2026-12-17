import { describe, expect, it, vi } from "vite-plus/test";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { parseCourseRouteKey } from "../learning/identifiers";
import {
  loadStaffAttempt,
  loadStaffAttempts,
  loadStaffGrades,
  loadStaffMembers,
  loadStaffOfferings,
  type StaffGrade,
} from "./data";

const routeKey = parseCourseRouteKey("security-fundamentals-spring-2026");
const otherRouteKey = parseCourseRouteKey("network-security-spring-2026");
const submittedAt = "2026-03-10T12:00:00.123456+00:00";

function uuid(index: number) {
  return `60000000-0000-4000-8000-${index.toString(16).padStart(12, "0")}`;
}

function client(data: unknown, error: { code: string; message: string } | null = null) {
  const rpc = vi.fn().mockResolvedValue({ data, error });
  return { rpc, supabase: { rpc } as unknown as SupabaseClient<Database> };
}

const offering = {
  track_key: "security-fundamentals",
  offering_key: "spring-2026",
  track_release_id: uuid(101),
  code: "SEC-101",
  offering_status: "published",
  membership_role: "staff",
  membership_status: "active",
  starts_at: null,
  ends_at: null,
  external_url: null,
  created_at: submittedAt,
  updated_at: submittedAt,
};

const rosterMember = {
  display_name: "Alex Student",
  role: "participant",
  status: "suspended",
  created_at: submittedAt,
  suspended_at: submittedAt,
  revoked_at: null,
};

function grade(eventId: number): StaffGrade {
  return {
    profile_id: uuid(eventId + 100),
    participant_display_name: "Alex Student",
    task_id: uuid(201),
    task_key: "reading-notes",
    task_version: "1.0.0",
    stage_key: "reflection",
    required: true,
    weight: 1,
    available_points_numerator: "1",
    available_points_denominator: "1",
    earned_points_numerator: "9007199254740993",
    earned_points_denominator: "9007199254740994",
    credit_numerator: "9007199254740993",
    credit_denominator: "9007199254740994",
    completion_source: "review",
    generation_id: uuid(eventId + 200),
    score_event_id: eventId,
    attempt_number: 1,
    completed_at: submittedAt,
    effective_deadline: null,
    generation_locked: true,
  };
}

function attempt(index: number) {
  return {
    submission_id: uuid(index),
    profile_id: uuid(index + 100),
    participant_display_name: "Alex Student",
    task_id: uuid(201),
    task_key: "reading-notes",
    task_version: "1.0.0",
    stage_key: "reflection",
    scoring_mode: "manual",
    verdict: "submitted_for_review",
    automatic_points_awarded_numerator: "0",
    automatic_points_awarded_denominator: "1",
    attempt_number: 1,
    generation_id: uuid(1000),
    submitted_at: submittedAt,
    current_completed: false,
    current_points_awarded_numerator: "0",
    current_points_awarded_denominator: "1",
    completion_source: null,
    review_event_id: null,
    review_completed: null,
    review_credit_numerator: null,
    review_credit_denominator: null,
    review_points_awarded_numerator: null,
    review_points_awarded_denominator: null,
    reviewed_at: null,
  };
}

function reviewedAttempt(index: number) {
  return {
    ...attempt(index),
    answer_available: false,
    submitted_answer: null,
    review_event_id: 203,
    review_completed: true,
    review_credit_numerator: "1",
    review_credit_denominator: "1",
    review_points_awarded_numerator: "2",
    review_points_awarded_denominator: "1",
    current_completed: true,
    current_points_awarded_numerator: "2",
    completion_source: "review",
    review_feedback: "The justification connected the evidence to the conclusion.",
    reviewer_profile_id: uuid(301),
    reviewer_display_name: "Course staff",
    reviewer_role: "staff",
    reviewed_at: submittedAt,
  };
}

describe("teaching staff reads", () => {
  it("only lists offerings with an active owner or staff membership", async () => {
    const { rpc, supabase } = client({
      offerings: [
        offering,
        {
          ...offering,
          offering_key: "draft-term",
          offering_status: "draft",
          membership_role: "owner",
        },
        { ...offering, offering_key: "participant-term", membership_role: "participant" },
        { ...offering, offering_key: "suspended-term", membership_status: "suspended" },
        { ...offering, offering_key: "revoked-term", membership_status: "revoked" },
      ],
      inactive_memberships: [],
    });

    const result = await loadStaffOfferings(supabase);
    expect(result).toHaveLength(2);
    expect(result).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ routeKey, role: "staff", status: "published" }),
        expect.objectContaining({
          routeKey: "security-fundamentals-draft-term",
          role: "owner",
          status: "draft",
        }),
      ]),
    );
    expect(rpc.mock.calls.map(([name]) => name)).toEqual(["list_my_offerings"]);
  });

  it("reads just the selected offering's roster and preserves membership status", async () => {
    const { rpc, supabase } = client(null);
    const abortSignal = vi.fn().mockResolvedValue({ data: [rosterMember], count: 1, error: null });
    const range = vi.fn().mockReturnValue({ abortSignal });
    rpc.mockReturnValueOnce({ range });

    await expect(loadStaffMembers(supabase, routeKey)).resolves.toEqual([
      expect.objectContaining(rosterMember),
    ]);
    expect(rpc).toHaveBeenCalledExactlyOnceWith(
      "list_offering_roster",
      { p_offering_route_key: routeKey },
      { count: "exact" },
    );
    expect(range).toHaveBeenCalledExactlyOnceWith(0, 999);
  });

  it("includes members beyond the API's 1,000-row ceiling", async () => {
    const { rpc, supabase } = client(null);
    const first = Array.from({ length: 1_000 }, (_, index) => ({
      ...rosterMember,
      display_name: `Student ${index}`,
    }));
    const final = { ...rosterMember, display_name: "Student 1000" };
    const abortSignal = vi
      .fn()
      .mockResolvedValueOnce({ data: first, count: 1_001, error: null })
      .mockResolvedValueOnce({ data: [final], count: 1_001, error: null });
    const range = vi.fn().mockReturnValue({ abortSignal });
    rpc.mockReturnValue({ range });

    const members = await loadStaffMembers(supabase, routeKey);
    expect(members).toHaveLength(1_001);
    expect(members.at(-1)).toMatchObject(final);
    expect(range).toHaveBeenCalledTimes(2);
    expect(range).toHaveBeenLastCalledWith(1_000, expect.any(Number));
    const deadline = abortSignal.mock.calls[0]?.[0];
    expect(deadline).toBeInstanceOf(AbortSignal);
    expect(abortSignal.mock.calls[1]?.[0]).toBe(deadline);
  });

  it("pages current stage grades by event ID and preserves exact credit", async () => {
    const grades = Array.from({ length: 51 }, (_, index) => grade(200 - index));
    const { rpc, supabase } = client(grades);
    const first = await loadStaffGrades(supabase, routeKey, { taskKey: "reading-notes" });
    expect(first).toEqual({ items: grades.slice(0, 50), next: 151 });
    expect(rpc).toHaveBeenNthCalledWith(1, "list_offering_task_scores", {
      p_offering_route_key: routeKey,
      p_task_key: "reading-notes",
      p_limit: 51,
    });

    const last = { ...grade(150), effective_deadline: submittedAt };
    rpc.mockResolvedValueOnce({ data: [last], error: null });
    await expect(
      loadStaffGrades(supabase, routeKey, { taskKey: "reading-notes", before: 151 }),
    ).resolves.toEqual({ items: [last] });
    expect(rpc).toHaveBeenNthCalledWith(2, "list_offering_task_scores", {
      p_offering_route_key: routeKey,
      p_task_key: "reading-notes",
      p_cursor_event_id: 151,
      p_limit: 51,
    });
  });

  it("rejects unsafe score cursors before requesting grades", async () => {
    const { rpc, supabase } = client([]);
    for (const before of [0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
      await expect(loadStaffGrades(supabase, routeKey, { before })).rejects.toThrow();
    }
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects malformed, out-of-order or out-of-scope stage grades", async () => {
    for (const data of [
      [{ ...grade(1), earned_points_denominator: "0" }],
      [{ ...grade(1), score_event_id: Number.MAX_SAFE_INTEGER + 1 }],
      [{ ...grade(1), task_key: "other-task" }],
      [grade(1), grade(2)],
      [grade(3)],
    ]) {
      await expect(
        loadStaffGrades(client(data).supabase, routeKey, {
          taskKey: "reading-notes",
          before: 3,
        }),
      ).rejects.toThrow();
    }
  });

  it("propagates a grade access denial instead of reporting an empty course", async () => {
    const { supabase } = client(null, { code: "PT404", message: "offering_not_found" });
    await expect(loadStaffGrades(supabase, otherRouteKey)).rejects.toMatchObject({
      name: "PublicRpcError",
      rpcCode: "PT404",
    });
  });

  it("paginates by attempt identity when submission times and display names coincide", async () => {
    const attempts = Array.from({ length: 51 }, (_, index) => attempt(200 - index));
    const { rpc, supabase } = client(attempts);
    const first = await loadStaffAttempts(supabase, routeKey, { taskKey: "reading-notes" });

    expect(first.items).toHaveLength(50);
    expect(first.items.map((row) => row.profile_id)).toEqual(
      attempts.slice(0, 50).map((row) => row.profile_id),
    );
    expect(first.next).toEqual({ submittedAt, submissionId: uuid(151) });
    expect(rpc).toHaveBeenNthCalledWith(1, "list_offering_task_submissions", {
      p_offering_route_key: routeKey,
      p_task_key: "reading-notes",
      p_limit: 51,
    });

    rpc.mockResolvedValueOnce({ data: [attempt(150)], error: null });
    const second = await loadStaffAttempts(supabase, routeKey, {
      taskKey: "reading-notes",
      before: { submittedAt, submissionId: uuid(151) },
    });
    expect(second.items).toHaveLength(1);
    expect(second.next).toBeUndefined();
    expect(rpc).toHaveBeenNthCalledWith(2, "list_offering_task_submissions", {
      p_offering_route_key: routeKey,
      p_task_key: "reading-notes",
      p_cursor_submitted_at: submittedAt,
      p_cursor_submission_id: uuid(151),
      p_limit: 51,
    });
  });

  it("returns a wrong-offering denial from the database", async () => {
    const { rpc, supabase } = client(null, { code: "PT404", message: "offering_not_found" });
    await expect(loadStaffAttempt(supabase, otherRouteKey, uuid(1))).rejects.toMatchObject({
      name: "PublicRpcError",
      rpcCode: "PT404",
    });
    expect(rpc).toHaveBeenCalledExactlyOnceWith("get_offering_task_submission", {
      p_offering_route_key: otherRouteKey,
      p_submission_id: uuid(1),
    });
  });

  it("preserves answer availability and previously published staff feedback", async () => {
    const detail = reviewedAttempt(1);
    await expect(
      loadStaffAttempt(client([detail]).supabase, routeKey, uuid(1)),
    ).resolves.toMatchObject({
      submission_id: uuid(1),
      answer_available: false,
      submitted_answer: null,
      review_feedback: detail.review_feedback,
    });
  });

  it("fails closed on empty, malformed or mismatched attempt details", async () => {
    for (const data of [
      [],
      [reviewedAttempt(1), reviewedAttempt(1)],
      [{ submission_id: uuid(1) }],
      [reviewedAttempt(2)],
    ]) {
      await expect(loadStaffAttempt(client(data).supabase, routeKey, uuid(1))).rejects.toThrow();
    }
  });
});
