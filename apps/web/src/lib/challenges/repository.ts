import { z } from "astro/zod";
import rawChallenges from "../../data/challenges.json";
import type { CourseDefinitionKey } from "../learning/identifiers";
import { courseDefinitionKeySchema } from "../learning/identifier-schemas";
import type { FlagChallengeData, MultipartChallengeData, MultipartStepData } from "./types";

const flagSchema = z.strictObject({
  courseDefinitionKey: courseDefinitionKeySchema,
  type: z.literal("flag"),
  requiresAnswer: z.literal(true),
  title: z.string().min(1),
  description: z.string().min(1),
  placeholder: z.string(),
  expectedFormat: z.string(),
  successMessage: z.string().min(1),
  errorMessage: z.string().min(1),
});

const multipartStepSchema = z.strictObject({
  id: z.string().min(1),
  requiresAnswer: z.boolean(),
  title: z.string().min(1),
  description: z.string().min(1),
  actionLabel: z.string().optional(),
  completedLabel: z.string().optional(),
  inputLabel: z.string().optional(),
  placeholder: z.string().optional(),
  errorMessage: z.string().optional(),
  successMessage: z.string().optional(),
});

const multipartSchema = z.strictObject({
  courseDefinitionKey: courseDefinitionKeySchema,
  type: z.literal("multipart"),
  title: z.string().min(1),
  description: z.string().min(1),
  steps: z.array(multipartStepSchema).min(1),
});

const challenges = z
  .record(z.string(), z.discriminatedUnion("type", [flagSchema, multipartSchema]))
  .parse(rawChallenges);

export type ChallengeFeedback = {
  successMessage: string;
  errorMessage: string;
};

export type ChallengeFeedbackResult =
  | ChallengeFeedback
  | { error: "challenge_not_found" | "challenge_step_not_found" };

function findChallenge(courseDefinitionKey: CourseDefinitionKey, activityId: string) {
  const challenge = challenges[activityId];
  return challenge?.courseDefinitionKey === courseDefinitionKey ? challenge : undefined;
}

function getChallenge(courseDefinitionKey: CourseDefinitionKey, activityId: string) {
  const challenge = findChallenge(courseDefinitionKey, activityId);
  if (!challenge) throw new Error(`Unknown challenge: ${activityId}`);
  return challenge;
}

export function getFlagChallenge(
  courseDefinitionKey: CourseDefinitionKey,
  activityId: string,
): FlagChallengeData {
  const challenge = getChallenge(courseDefinitionKey, activityId);
  if (challenge.type !== "flag") {
    throw new Error(`Challenge ${activityId} is not a flag challenge`);
  }
  return {
    type: challenge.type,
    requiresAnswer: challenge.requiresAnswer,
    title: challenge.title,
    description: challenge.description,
    placeholder: challenge.placeholder,
    expectedFormat: challenge.expectedFormat,
  };
}

export function getMultipartChallenge(
  courseDefinitionKey: CourseDefinitionKey,
  activityId: string,
): MultipartChallengeData {
  const challenge = getChallenge(courseDefinitionKey, activityId);
  if (challenge.type !== "multipart") {
    throw new Error(`Challenge ${activityId} is not a multipart challenge`);
  }
  return {
    type: challenge.type,
    title: challenge.title,
    description: challenge.description,
    steps: challenge.steps.map((step): MultipartStepData => ({
      id: step.id,
      title: step.title,
      description: step.description,
      requiresAnswer: step.requiresAnswer,
      ...(step.actionLabel ? { actionLabel: step.actionLabel } : {}),
      ...(step.completedLabel ? { completedLabel: step.completedLabel } : {}),
      ...(step.inputLabel ? { inputLabel: step.inputLabel } : {}),
      ...(step.placeholder ? { placeholder: step.placeholder } : {}),
    })),
  };
}

export function getChallengeFeedback(
  courseDefinitionKey: CourseDefinitionKey,
  activityId: string,
  stepId: string | null,
): ChallengeFeedbackResult {
  const challenge = findChallenge(courseDefinitionKey, activityId);
  if (!challenge) return { error: "challenge_not_found" };

  if (challenge.type === "flag") {
    if (stepId !== null) return { error: "challenge_not_found" };
    return {
      successMessage: challenge.successMessage,
      errorMessage: challenge.errorMessage,
    };
  }

  if (stepId === null) return { error: "challenge_step_not_found" };
  const step = challenge.steps.find((candidate) => candidate.id === stepId);
  if (!step) return { error: "challenge_step_not_found" };
  return {
    successMessage: step.successMessage ?? step.completedLabel ?? "Checkpoint complete.",
    errorMessage: step.errorMessage ?? "The checkpoint could not be verified.",
  };
}
