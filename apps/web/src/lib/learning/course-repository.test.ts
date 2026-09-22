import { describe, expect, it } from "vite-plus/test";
import { parseCourseRepository } from "./course-repository";

describe("course repository RPC contract", () => {
  it("distinguishes unavailable and available unrequested repositories", () => {
    expect(
      parseCourseRepository({ offering_key: "test-course-a-local", state: "unavailable" }),
    ).toEqual({ offeringKey: "test-course-a-local", state: "unavailable" });
    expect(
      parseCourseRepository({ offering_key: "test-course-a-local", state: "not_requested" }),
    ).toEqual({ offeringKey: "test-course-a-local", state: "not_requested" });
  });

  it("requires a URL and name for a ready repository", () => {
    const response = {
      offering_key: "test-course-a-local",
      state: "ready",
      repository_name: "submissions-test-course-a-local-learner",
      repository_url: "https://github.example.test/submissions-test-course-a-local-learner",
      requested_at: "2026-09-22T08:00:00+00:00",
      updated_at: "2026-09-22T08:01:00+00:00",
    };

    expect(parseCourseRepository(response)).toMatchObject({
      state: "ready",
      repositoryName: "submissions-test-course-a-local-learner",
      repositoryUrl: response.repository_url,
    });
    expect(() => parseCourseRepository({ ...response, repository_url: undefined })).toThrow();
  });

  it("rejects unrecognized response fields", () => {
    expect(() =>
      parseCourseRepository({
        offering_key: "test-course-a-local",
        state: "not_requested",
        repository_url: "https://unexpected.example.test",
      }),
    ).toThrow();
  });
});
