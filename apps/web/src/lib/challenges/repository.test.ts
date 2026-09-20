import { globSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vite-plus/test";
import rawChallenges from "../../data/challenges.json";
import { parseCourseDefinitionKey } from "../learning/identifiers";
import { getChallengeFeedback, getFlagChallenge, getMultipartChallenge } from "./repository";

const courseDefinitionKey = parseCourseDefinitionKey("test-course-a");

describe("challenge repository", () => {
  it("keeps course challenge metadata complete, used, and answer-free", () => {
    const courses = new URL("../../../../../courses/", import.meta.url);
    const referenced = new Set<string>();
    const referencePattern =
      /<(?:FlagChallenge|MultipartLab)\b[^>]*\bassignmentKey=["']([^"']+)["']/g;

    for (const sourcePath of globSync("**/*.mdx", { cwd: courses })) {
      const source = readFileSync(new URL(sourcePath, courses), "utf8");
      for (const match of source.matchAll(referencePattern)) {
        const assignmentKey = match[1];
        if (assignmentKey) referenced.add(assignmentKey);
      }
    }

    expect([...referenced].sort()).toEqual(Object.keys(rawChallenges).sort());
    expect(JSON.stringify(rawChallenges)).not.toContain('"answer"');
  });

  it("never exposes a flag answer to the rendering layer", () => {
    const challenge = getFlagChallenge(courseDefinitionKey, "investigation-flag");

    expect(challenge.type).toBe("flag");
    expect(challenge).not.toHaveProperty("answer");
    expect(challenge).not.toHaveProperty("successMessage");
  });

  it("describes answer requirements without exposing multipart answers", () => {
    const challenge = getMultipartChallenge(courseDefinitionKey, "packet-triage");

    expect(challenge.steps.some((step) => step.requiresAnswer)).toBe(true);
    expect(JSON.stringify(challenge.steps)).not.toContain('"answer"');
  });

  it("rejects unknown challenge identifiers", () => {
    expect(() => getFlagChallenge(courseDefinitionKey, "missing-challenge")).toThrow(
      "Unknown challenge",
    );
  });

  it("rejects a challenge owned by another course definition", () => {
    expect(() =>
      getFlagChallenge(parseCourseDefinitionKey("test-course-b"), "investigation-flag"),
    ).toThrow("Unknown challenge");
  });

  it("provides feedback without evaluating the answer locally", () => {
    expect(getChallengeFeedback(courseDefinitionKey, "investigation-flag", null)).toEqual({
      successMessage: "Correct. The investigation checkpoint is complete.",
      errorMessage: "That flag does not match. Recheck the TTL delta and casing.",
    });
    expect(
      getChallengeFeedback(parseCourseDefinitionKey("test-course-b"), "investigation-flag", null),
    ).toEqual({ error: "challenge_not_found" });
  });
});
