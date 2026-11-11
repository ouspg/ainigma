import { describe, expect, it } from "vite-plus/test";
import type {
  AssignmentWorkspaceAnswerResponse,
  AssignmentWorkspaceResponse,
} from "../../lib/assignment-workspace/contract";
import { getMessages } from "../../lib/i18n";
import {
  assignmentWorkspaceDisplayState,
  assignmentWorkspaceSubmissionFeedback,
  bannerAnnouncement,
} from "./AssignmentWorkspaceIsland";

const copy = getMessages("en").assignmentWorkspace;
const response = {
  workspace: {
    assignmentId: "70000000-0000-4000-8000-000000000001",
    assignmentKey: "shellcoding-lab3-task-3a",
    assignmentVersion: "1.0.0",
    hasInstance: true,
    state: "ready",
    generationId: "70000000-0000-4000-8000-000000000002",
    instanceId: "70000000-0000-4000-8000-000000000003",
    requestedAt: "2026-09-19T09:55:00Z",
    failureCode: null,
    supportReference: null,
  },
  progress: { status: "in-progress", effectiveDeadline: null, generationLocked: false },
  downloads: [],
  answers: [{ subpartKey: "answer", completed: false }],
  connection: null,
} satisfies AssignmentWorkspaceResponse;

describe("assignment workspace presentation", () => {
  it("keeps the flag form available for an unfinished ready assignment", () => {
    expect(assignmentWorkspaceDisplayState(response, false, false, copy)).toMatchObject({
      isCompleted: false,
      isWorkspaceReady: true,
      showAnswerForms: true,
      label: copy.state.labReady,
      canStart: false,
    });
  });

  it.each(["ready", "stopping", "stopped"] as const)(
    "keeps overall completion visible when the instance is %s",
    (state) => {
      const completed = {
        ...response,
        workspace: { ...response.workspace, state },
        progress: { status: "completed" as const, effectiveDeadline: null, generationLocked: true },
        answers: [{ subpartKey: "answer", completed: true }],
      } satisfies AssignmentWorkspaceResponse;
      expect(assignmentWorkspaceDisplayState(completed, false, false, copy)).toMatchObject({
        isCompleted: true,
        showAnswerForms: false,
        label: copy.state.completed,
        canStart: false,
        statusVariant: "success",
      });
    },
  );

  it("does not infer overall completion from one accepted subpart", () => {
    const partial = {
      ...response,
      workspace: { ...response.workspace, state: "stopped" as const },
      progress: { status: "in-progress" as const, effectiveDeadline: null, generationLocked: true },
      answers: [{ subpartKey: "answer", completed: true }],
    } satisfies AssignmentWorkspaceResponse;
    expect(assignmentWorkspaceDisplayState(partial, false, false, copy)).toMatchObject({
      isCompleted: false,
      canStart: false,
      label: copy.state.stopped,
    });
  });

  it("keeps optional unanswered subparts available after required work is complete", () => {
    const completed = {
      ...response,
      progress: { status: "completed" as const, effectiveDeadline: null, generationLocked: true },
      answers: [
        { subpartKey: "answer", completed: true },
        { subpartKey: "optional", completed: false },
      ],
    } satisfies AssignmentWorkspaceResponse;
    expect(assignmentWorkspaceDisplayState(completed, false, false, copy)).toMatchObject({
      isCompleted: true,
      showAnswerForms: true,
      canStart: false,
    });
  });
});

describe("assignment submission confirmation", () => {
  const accepted = {
    generationId: response.workspace.generationId,
    subpartKey: "answer",
    verdict: "correct",
  } satisfies AssignmentWorkspaceAnswerResponse;

  it.each(["ready", "stopping", "stopped"] as const)(
    "keeps confirmation after the answer form disappears and the workspace is %s",
    (state) => {
      const completed = {
        ...response,
        workspace: { ...response.workspace, state },
        progress: { ...response.progress, status: "completed" as const },
        answers: [{ subpartKey: "answer", completed: true }],
      } satisfies AssignmentWorkspaceResponse;

      expect(assignmentWorkspaceDisplayState(completed, false, false, copy).showAnswerForms).toBe(
        false,
      );
      expect(assignmentWorkspaceSubmissionFeedback(completed, accepted, "flag", copy)).toEqual({
        title: "Correct flag.",
        description: "Task completed.",
      });
    },
  );

  it("confirms a correct part without claiming the whole task is complete", () => {
    const partial = {
      ...response,
      answers: [
        { subpartKey: "answer", completed: true },
        { subpartKey: "next", completed: false },
      ],
    } satisfies AssignmentWorkspaceResponse;

    expect(assignmentWorkspaceSubmissionFeedback(partial, accepted, "answer", copy)).toEqual({
      title: "Correct answer.",
      description: "Part completed.",
    });
  });

  it("shows saved completion on a later visit without inventing a submission verdict", () => {
    const completed = {
      ...response,
      progress: { ...response.progress, status: "completed" as const },
    } satisfies AssignmentWorkspaceResponse;

    expect(assignmentWorkspaceSubmissionFeedback(completed, null, "flag", copy)).toEqual({
      title: "Task completed.",
    });
  });

  it.each(["submitted_for_review", "incorrect", "invalid_format", "verifier_error"] as const)(
    "does not describe %s as correct or complete",
    (verdict) => {
      expect(
        assignmentWorkspaceSubmissionFeedback(response, { ...accepted, verdict }, "flag", copy),
      ).toBeNull();
    },
  );

  it("does not carry a verdict into another generation or subpart", () => {
    expect(
      assignmentWorkspaceSubmissionFeedback(
        response,
        { ...accepted, generationId: "70000000-0000-4000-8000-000000000099" },
        "flag",
        copy,
      ),
    ).toBeNull();
    expect(
      assignmentWorkspaceSubmissionFeedback(
        response,
        { ...accepted, subpartKey: "other" },
        "flag",
        copy,
      ),
    ).toBeNull();
  });

  it("localizes the confirmation", () => {
    expect(
      assignmentWorkspaceSubmissionFeedback(
        response,
        accepted,
        "flag",
        getMessages("fi").assignmentWorkspace,
      ),
    ).toEqual({ title: "Oikea lippu.", description: "Osatehtävä suoritettu." });
  });
});

describe("assignment banner announcements", () => {
  it("leaves a banner present on load to the page reading", () => {
    expect(bannerAnnouncement(undefined, "Task completed")).toBeNull();
  });

  it("announces a banner that appears or changes after load", () => {
    expect(bannerAnnouncement(null, "Flag accepted")).toBe("Flag accepted");
    expect(bannerAnnouncement("Part completed", "Task completed")).toBe("Task completed");
  });

  it("does not repeat an unchanged banner or announce its removal", () => {
    expect(bannerAnnouncement("Flag accepted", "Flag accepted")).toBeNull();
    expect(bannerAnnouncement("Flag accepted", null)).toBeNull();
  });
});
