import { useRef, useState, type SubmitEvent } from "react";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput, type TextInputStatus } from "@astryxdesign/core/TextInput";
import { CircleCheck } from "lucide-react";
import {
  createWorkspaceAnswerIdempotencyKey,
  submitAssignmentWorkspaceAnswer,
} from "../../lib/assignment-workspace/client";
import type { AssignmentWorkspaceAnswerResponse } from "../../lib/assignment-workspace/contract";
import type { AssignmentWorksheetQuestion } from "../../lib/assignment-workspace/worksheet";
import type { getMessages } from "../../lib/i18n";
import type { CourseRouteKey } from "../../lib/learning/identifiers";

export type AnswerAvailability =
  | { state: "ready"; generationId: string }
  | { state: "disabled"; reason: string };

interface Props {
  assignmentKey: string;
  courseRouteKey: CourseRouteKey;
  availability: AnswerAvailability;
  subpartKey: string;
  label: string;
  buttonLabel: string;
  completed: boolean;
  question?: AssignmentWorksheetQuestion;
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"]["answer"];
  onSubmitted: (result?: AssignmentWorkspaceAnswerResponse) => void;
}

export default function AssignmentAnswerForm({
  assignmentKey,
  courseRouteKey,
  availability,
  subpartKey,
  label,
  buttonLabel,
  completed,
  question,
  copy,
  onSubmitted,
}: Props) {
  const [value, setValue] = useState("");
  const [acceptedValue, setAcceptedValue] = useState<string | null>(null);
  const [status, setStatus] = useState<TextInputStatus | undefined>();
  const [isSubmitting, setIsSubmitting] = useState(false);
  const idempotencyKey = useRef<string | null>(null);

  if (completed || acceptedValue !== null) {
    return question ? (
      <VStack className="assignment-answer-accepted" gap={1} role="status">
        <HStack gap={2} vAlign="center">
          <CircleCheck size={18} aria-hidden="true" />
          <Text type="supporting" color="inherit" weight="semibold">
            {copy.complete}
          </Text>
        </HStack>
        {acceptedValue !== null && (
          <Text type="code" className="assignment-answer-value">
            {acceptedValue}
          </Text>
        )}
      </VStack>
    ) : (
      <Text type="supporting">
        {label}: {copy.complete}
      </Text>
    );
  }

  const submit = async (event: SubmitEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (isSubmitting || availability.state !== "ready") return;
    if (!value.trim()) {
      setStatus({ type: "error", message: copy.empty });
      return;
    }
    idempotencyKey.current ??= createWorkspaceAnswerIdempotencyKey();
    setIsSubmitting(true);
    const outcome = await submitAssignmentWorkspaceAnswer(
      courseRouteKey,
      assignmentKey,
      subpartKey,
      value,
      idempotencyKey.current,
    );
    setIsSubmitting(false);
    if (outcome.status === "unavailable") {
      setStatus({ type: "warning", message: copy.unavailable });
      return;
    }
    if (outcome.status === "rate_limited") {
      setStatus({ type: "warning", message: copy.rateLimited });
      return;
    }
    const result = outcome.value;
    idempotencyKey.current = null;
    if (result.subpartKey !== subpartKey || result.generationId !== availability.generationId) {
      setStatus({ type: "warning", message: copy.changed });
      onSubmitted();
      return;
    }
    switch (result.verdict) {
      case "correct":
        setAcceptedValue(value);
        break;
      case "incorrect":
        setStatus({ type: "error", message: copy.incorrect });
        break;
      case "invalid_format":
        setStatus({ type: "error", message: copy.invalidFormat });
        break;
      case "verifier_error":
        setStatus({ type: "warning", message: copy.verifierError });
        break;
      case "submitted_for_review":
        setStatus({ type: "success", message: copy.submittedForReview });
        break;
    }
    onSubmitted(result);
  };

  const input = (
    <TextInput
      {...(question ? { controlClassName: "assignment-answer-input" } : {})}
      autoComplete="off"
      hasClear={!question}
      isRequired={!question}
      isLabelHidden={question !== undefined}
      isDisabled={isSubmitting || availability.state === "disabled"}
      {...(availability.state === "disabled" ? { disabledMessage: availability.reason } : {})}
      label={label}
      {...(question?.placeholder ? { placeholder: question.placeholder } : {})}
      {...(question?.hint ? { description: question.hint } : {})}
      onChange={(nextValue) => {
        setValue(nextValue);
        setStatus(undefined);
        idempotencyKey.current = null;
      }}
      {...(status ? { status } : {})}
      statusVariant="detached"
      value={value}
      width="100%"
    />
  );
  const button = (
    <Button
      isDisabled={availability.state === "disabled"}
      isLoading={isSubmitting}
      label={buttonLabel}
      type="submit"
      variant={question ? "secondary" : "primary"}
    />
  );

  return (
    <form onSubmit={(event) => void submit(event)} aria-label={label}>
      <VStack gap={2}>
        {question ? (
          <HStack gap={2} vAlign="start">
            {input}
            {button}
          </HStack>
        ) : (
          <VStack gap={3}>
            {input}
            <HStack gap={3}>{button}</HStack>
          </VStack>
        )}
        {question?.hint && (
          <Text type="supporting" color="secondary" aria-hidden="true">
            {question.hint}
          </Text>
        )}
      </VStack>
    </form>
  );
}
