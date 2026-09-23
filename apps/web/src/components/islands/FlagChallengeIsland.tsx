import { useRef, useState, type SubmitEvent } from "react";
import { Button } from "@astryxdesign/core/Button";
import { TextInput, type TextInputStatus } from "@astryxdesign/core/TextInput";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Text } from "@astryxdesign/core/Text";
import { createIdempotencyKey, submitChallenge } from "../../lib/challenges/client";
import type { FlagChallengeData } from "../../lib/challenges/types";
import type { CourseRouteKey } from "../../lib/learning/identifiers";
import { useAssignmentProgress } from "../../lib/progress/use-assignment-progress";
import AssignmentIsland from "./AssignmentIsland";

interface Props {
  assignmentKey: string;
  challenge: FlagChallengeData;
  courseRouteKey: CourseRouteKey;
}

type Result = "idle" | "incorrect" | "correct";

export default function FlagChallengeIsland({ assignmentKey, challenge, courseRouteKey }: Props) {
  const [value, setValue] = useState("");
  const [result, setResult] = useState<Result>("idle");
  const [message, setMessage] = useState("");
  const [isSubmitting, setIsSubmitting] = useState(false);
  const { progress, isLoading, hasError, refresh, updateProgress } = useAssignmentProgress(
    courseRouteKey,
    assignmentKey,
  );
  const submissionKeyRef = useRef("");

  const isComplete = result === "correct" || progress?.status === "completed";
  const isInteractionDisabled = isLoading || hasError || progress === null || isComplete;
  const statusLabel = isLoading
    ? "Loading"
    : hasError
      ? "Unavailable"
      : isComplete
        ? "Complete"
        : "Open";

  const status: TextInputStatus | undefined = isComplete
    ? { type: "success", message: message || "Checkpoint complete." }
    : result === "incorrect"
      ? { type: "error", message }
      : undefined;

  const submit = async (event: SubmitEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!value.trim()) {
      setResult("incorrect");
      setMessage("Enter a flag before checking it.");
      return;
    }
    if (isInteractionDisabled) {
      return;
    }
    setIsSubmitting(true);
    if (!submissionKeyRef.current) submissionKeyRef.current = createIdempotencyKey();
    const evaluation = await submitChallenge(courseRouteKey, {
      type: "flag",
      assignmentKey,
      value,
      idempotencyKey: submissionKeyRef.current,
    });
    if (!evaluation) {
      setResult("incorrect");
      setMessage("The activity is temporarily unavailable.");
      setIsSubmitting(false);
      return;
    }
    setResult(evaluation.isCorrect ? "correct" : "incorrect");
    setMessage(evaluation.message);
    setIsSubmitting(false);
    submissionKeyRef.current = "";
    updateProgress(evaluation.progress);
  };

  return (
    <AssignmentIsland
      eyebrow="Final checkpoint"
      title={challenge.title}
      description={challenge.description}
      status={
        <HStack gap={2} vAlign="center">
          <StatusDot label={statusLabel} variant={isComplete ? "success" : "neutral"} />
          <Text type="supporting" color="secondary">
            {statusLabel}
          </Text>
        </HStack>
      }
    >
      <form onSubmit={(event) => void submit(event)}>
        <VStack gap={4}>
          <TextInput
            hasClear
            isDisabled={isInteractionDisabled}
            isRequired
            label="Flag"
            onChange={(nextValue) => {
              setValue(nextValue);
              if (result === "incorrect") {
                setResult("idle");
                setMessage("");
              }
            }}
            placeholder={challenge.placeholder}
            {...(status ? { status } : {})}
            value={value}
            width="100%"
          />

          <HStack gap={3} vAlign="center" wrap="wrap">
            <Button
              isDisabled={isInteractionDisabled}
              isLoading={isSubmitting}
              label={isComplete ? "Flag accepted" : "Check flag"}
              type="submit"
              variant="primary"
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
            <Text type="supporting" color="secondary">
              Expected form: {challenge.expectedFormat}
            </Text>
          </HStack>
        </VStack>
      </form>
    </AssignmentIsland>
  );
}
