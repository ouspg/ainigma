import { useRef, useState, type SubmitEvent } from "react";
import { Button } from "@astryxdesign/core/Button";
import { Divider } from "@astryxdesign/core/Divider";
import { ProgressBar } from "@astryxdesign/core/ProgressBar";
import { TextInput, type TextInputStatus } from "@astryxdesign/core/TextInput";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Text } from "@astryxdesign/core/Text";
import { createIdempotencyKey, submitChallenge } from "../../lib/challenges/client";
import type { MultipartChallengeData } from "../../lib/challenges/types";
import type { CourseRouteKey } from "../../lib/learning/identifiers";
import { useAssignmentProgress } from "../../lib/progress/use-assignment-progress";
import AssignmentIsland from "./AssignmentIsland";

interface Props {
  assignmentKey: string;
  challenge: MultipartChallengeData;
  courseRouteKey: CourseRouteKey;
}

export default function MultipartLabIsland({ assignmentKey, challenge, courseRouteKey }: Props) {
  const [values, setValues] = useState<Record<string, string>>({});
  const [feedback, setFeedback] = useState<Record<string, { isCorrect: boolean; message: string }>>(
    {},
  );
  const [submittingStep, setSubmittingStep] = useState<string | null>(null);
  const { progress, isLoading, hasError, refresh, updateProgress } = useAssignmentProgress(
    courseRouteKey,
    assignmentKey,
  );
  const submissionKeysRef = useRef<Record<string, string>>({});
  const completedIds = new Set(progress?.completedSteps ?? []);
  const completed = challenge.steps.map((step) => completedIds.has(step.id));

  const completedSteps = completed.filter(Boolean).length;
  const isComplete = progress?.status === "completed";
  const canInteract = progress !== null && !isLoading && !hasError && !isComplete;
  const statusLabel = isLoading
    ? "Loading"
    : hasError
      ? "Unavailable"
      : `${completedSteps} of ${challenge.steps.length}`;

  const getSubmissionKey = (stepId: string): string => {
    const existingKey = submissionKeysRef.current[stepId];
    if (existingKey) return existingKey;
    const nextKey = createIdempotencyKey();
    submissionKeysRef.current[stepId] = nextKey;
    return nextKey;
  };

  const checkStep = async (index: number, event: SubmitEvent<HTMLFormElement>) => {
    event.preventDefault();
    const step = challenge.steps[index];
    const previousIsComplete = index === 0 || completed[index - 1];
    if (!step?.requiresAnswer || !canInteract || !previousIsComplete) return;
    setSubmittingStep(step.id);
    const evaluation = await submitChallenge(courseRouteKey, {
      type: "step",
      assignmentKey,
      stepId: step.id,
      value: values[step.id] ?? "",
      idempotencyKey: getSubmissionKey(step.id),
    });
    if (!evaluation) {
      setFeedback((current) => ({
        ...current,
        [step.id]: {
          isCorrect: false,
          message: "The activity is temporarily unavailable.",
        },
      }));
      setSubmittingStep(null);
      return;
    }
    setFeedback((current) => ({ ...current, [step.id]: evaluation }));
    updateProgress(evaluation.progress);
    delete submissionKeysRef.current[step.id];
    setSubmittingStep(null);
  };

  const markStepComplete = async (index: number) => {
    const step = challenge.steps[index];
    const previousIsComplete = index === 0 || completed[index - 1];
    if (!step || step.requiresAnswer || !canInteract || !previousIsComplete) return;
    setSubmittingStep(step.id);
    const evaluation = await submitChallenge(courseRouteKey, {
      type: "bookmark",
      assignmentKey,
      stepId: step.id,
      idempotencyKey: getSubmissionKey(step.id),
    });
    if (!evaluation) {
      setFeedback((current) => ({
        ...current,
        [step.id]: {
          isCorrect: false,
          message: "The activity is temporarily unavailable.",
        },
      }));
      setSubmittingStep(null);
      return;
    }
    setFeedback((current) => ({ ...current, [step.id]: evaluation }));
    updateProgress(evaluation.progress);
    delete submissionKeysRef.current[step.id];
    setSubmittingStep(null);
  };

  return (
    <AssignmentIsland
      eyebrow="Guided analysis"
      title={challenge.title}
      description={challenge.description}
      status={
        <Text type="supporting" color="secondary" hasTabularNumbers>
          {statusLabel}
        </Text>
      }
    >
      <ProgressBar
        isLabelHidden
        label={`${challenge.title} progress`}
        max={challenge.steps.length}
        value={completedSteps}
        variant={isComplete ? "success" : "accent"}
      />
      {hasError && (
        <Button
          isLoading={isLoading}
          label="Try again"
          onClick={() => void refresh()}
          size="sm"
          variant="secondary"
        />
      )}

      {challenge.steps.map((step, index) => {
        const stepIsComplete = completed[index] ?? false;
        const previousIsComplete = index === 0 || completed[index - 1] === true;
        const stepFeedback = feedback[step.id];
        const disabledMessage = isLoading
          ? "Loading progress"
          : hasError
            ? "Progress unavailable"
            : !previousIsComplete
              ? "Complete the previous checkpoint first"
              : null;
        const inputStatus: TextInputStatus | undefined = stepIsComplete
          ? { type: "success", message: stepFeedback?.message ?? "Checkpoint complete." }
          : stepFeedback
            ? { type: "error", message: stepFeedback.message }
            : undefined;

        return (
          <VStack key={step.id} gap={3}>
            {index > 0 && <Divider />}
            <HStack gap={3} vAlign="start">
              <StatusDot
                label={stepIsComplete ? "Completed" : "Not completed"}
                variant={stepIsComplete ? "success" : "neutral"}
              />
              <StackItem size="fill">
                <VStack gap={3}>
                  <VStack gap={1}>
                    <Text type="body" weight="medium">
                      {index + 1}. {step.title}
                    </Text>
                    <Text type="supporting" color="secondary">
                      {step.description}
                    </Text>
                  </VStack>
                  {step.requiresAnswer ? (
                    <form onSubmit={(event) => void checkStep(index, event)}>
                      <VStack gap={3}>
                        <TextInput
                          isDisabled={!canInteract || !previousIsComplete || stepIsComplete}
                          {...(disabledMessage ? { disabledMessage } : {})}
                          isRequired
                          label={step.inputLabel ?? step.title}
                          onChange={(nextValue) => {
                            setValues((current) => ({ ...current, [step.id]: nextValue }));
                            setFeedback((current) => {
                              const next = { ...current };
                              delete next[step.id];
                              return next;
                            });
                          }}
                          {...(step.placeholder ? { placeholder: step.placeholder } : {})}
                          {...(inputStatus ? { status: inputStatus } : {})}
                          value={values[step.id] ?? ""}
                          width="100%"
                        />
                        <Button
                          isDisabled={!canInteract || !previousIsComplete || stepIsComplete}
                          isLoading={submittingStep === step.id}
                          label={stepIsComplete ? "Answer accepted" : "Check answer"}
                          type="submit"
                          variant="primary"
                        />
                      </VStack>
                    </form>
                  ) : (
                    <Button
                      isDisabled={!canInteract || !previousIsComplete || stepIsComplete}
                      isLoading={submittingStep === step.id}
                      label={
                        stepIsComplete
                          ? (step.completedLabel ?? "Completed")
                          : (step.actionLabel ?? "Mark complete")
                      }
                      onClick={() => void markStepComplete(index)}
                      size="sm"
                      variant="secondary"
                    />
                  )}
                </VStack>
              </StackItem>
            </HStack>
          </VStack>
        );
      })}
    </AssignmentIsland>
  );
}
