import { useCallback, useEffect, useMemo, useRef, useState, type SubmitEvent } from "react";
import { Button } from "@astryxdesign/core/Button";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Table, TableBody, TableCell, TableRow } from "@astryxdesign/core/Table";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput, type TextInputStatus } from "@astryxdesign/core/TextInput";
import {
  controlAssignmentInstance,
  createWorkspaceAnswerIdempotencyKey,
  createWorkspaceIdempotencyKey,
  loadAssignmentWorkspace,
  revealChallengeTicket,
  rotateChallengeTicket,
  startAssignmentWorkspace,
  submitAssignmentWorkspaceAnswer,
} from "../../lib/assignment-workspace/client";
import { challengeConnectionExamples } from "../../lib/assignment-workspace/examples";
import { announceAssignmentWorkspaceChanged } from "../../lib/assignment-workspace/events";
import type {
  AssignmentWorkspaceResponse,
  AssignmentWorkspaceStatus,
  ChallengeTicket,
} from "../../lib/assignment-workspace/contract";
import { getMessages, type Locale } from "../../lib/i18n";
import type { CourseRouteKey } from "../../lib/learning/identifiers";
import AssignmentIsland from "./AssignmentIsland";

interface Props {
  assignmentKey: string;
  answerKind: "answer" | "flag";
  locale: Locale;
  courseRouteKey: CourseRouteKey;
}

const pollingStates = new Set<AssignmentWorkspaceStatus["state"]>([
  "building",
  "waiting_for_capacity",
  "provisioning",
  "stopping",
]);

function formatBytes(value: number): string {
  if (value < 1024) return `${value} B`;
  if (value < 1024 * 1024) return `${Math.floor(value / 1024)} KiB`;
  return `${Math.floor(value / (1024 * 1024))} MiB`;
}

function connectionErrorRows(
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"],
): readonly { code: string; description: string }[] {
  const { connectionErrors } = copy;
  return [
    connectionErrors.unauthorized,
    connectionErrors.restricted,
    connectionErrors.busy,
    connectionErrors.unavailable,
  ];
}

function workspaceLabel(
  workspace: AssignmentWorkspaceStatus | null,
  hasError: boolean,
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"],
): string {
  if (hasError) return copy.state.unavailable;
  if (!workspace) return copy.state.loading;
  switch (workspace.state) {
    case "not_started":
      return copy.state.notStarted;
    case "building":
      return workspace.hasInstance ? copy.state.preparingLabFiles : copy.state.preparingFiles;
    case "waiting_for_capacity":
      return copy.state.waitingForCapacity;
    case "provisioning":
      return copy.state.startingEnvironment;
    case "ready":
      return workspace.hasInstance ? copy.state.labReady : copy.state.filesReady;
    case "stopping":
      return copy.state.stopping;
    case "stopped":
      return copy.state.stopped;
    case "failed":
      return copy.state.failed;
  }
}

export function assignmentWorkspaceDisplayState(
  response: AssignmentWorkspaceResponse | null,
  hasError: boolean,
  isLoading: boolean,
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"],
) {
  const workspace = response?.workspace ?? null;
  const isCompleted = !hasError && response?.progress.status === "completed";
  const isWorkspaceReady = !hasError && workspace?.state === "ready";
  return {
    isCompleted,
    isWorkspaceReady,
    showAnswerForms:
      isWorkspaceReady &&
      workspace?.generationId != null &&
      (response?.answers.length ?? 0) > 0 &&
      (!isCompleted || response?.answers.some((answer) => !answer.completed) === true),
    label: isCompleted
      ? copy.state.completed
      : isLoading
        ? copy.state.loading
        : workspaceLabel(workspace, hasError, copy),
    canStart:
      !hasError &&
      !isCompleted &&
      response?.progress.generationLocked !== true &&
      (workspace?.state === "not_started" ||
        workspace?.state === "stopped" ||
        workspace?.state === "failed"),
    statusVariant:
      isCompleted || isWorkspaceReady
        ? ("success" as const)
        : hasError || workspace?.state === "failed"
          ? ("error" as const)
          : ("neutral" as const),
  };
}

function failureMessage(
  code: string | null,
  hasInstance: boolean,
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"],
): string {
  switch (code) {
    case "artifact_build_failed":
      return hasInstance ? copy.failure.labFiles : copy.failure.assignmentFiles;
    case "instance_provision_failed":
      return copy.failure.environment;
    default:
      return hasInstance ? copy.failure.lab : copy.failure.assignmentFiles;
  }
}

function formatCopy(template: string, values: Readonly<Record<string, string | number>>): string {
  return template.replace(/\{([^}]+)\}/g, (_, key: string) => String(values[key] ?? ""));
}

function formatRefillRate(
  burst: number,
  tokens: number,
  seconds: number,
  template: string,
): string {
  let divisor = tokens;
  let remainder = seconds;
  while (remainder !== 0) {
    [divisor, remainder] = [remainder, divisor % remainder];
  }
  return formatCopy(template, {
    burst,
    tokens: tokens / divisor,
    seconds: seconds / divisor,
  });
}

function formatTimestamp(value: string, locale: Locale): string {
  return new Intl.DateTimeFormat(locale === "fi" ? "fi-FI" : "en", {
    dateStyle: "medium",
    timeStyle: "short",
  }).format(new Date(value));
}

function connectionOutcomeLabel(
  outcome: string,
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"],
): string {
  return outcome in copy.outcome
    ? copy.outcome[outcome as keyof typeof copy.outcome]
    : copy.outcome.other;
}

function Detail({ label, value }: { label: string; value: string }) {
  return (
    <HStack gap={3} vAlign="start">
      <StackItem size="fill">
        <Text type="supporting" color="secondary">
          {label}
        </Text>
      </StackItem>
      <StackItem size="static">
        <Text type="supporting" weight="medium">
          {value}
        </Text>
      </StackItem>
    </HStack>
  );
}

interface AnswerFormProps {
  assignmentKey: string;
  courseRouteKey: CourseRouteKey;
  generationId: string;
  subpartKey: string;
  label: string;
  buttonLabel: string;
  completed: boolean;
  copy: ReturnType<typeof getMessages>["assignmentWorkspace"]["answer"];
  onSubmitted: () => void;
}

function AnswerForm({
  assignmentKey,
  courseRouteKey,
  generationId,
  subpartKey,
  label,
  buttonLabel,
  completed,
  copy,
  onSubmitted,
}: AnswerFormProps) {
  const [value, setValue] = useState("");
  const [status, setStatus] = useState<TextInputStatus | undefined>();
  const [isSubmitting, setIsSubmitting] = useState(false);
  const idempotencyKey = useRef<string | null>(null);

  if (completed) {
    return (
      <Text type="supporting">
        {label}: {copy.complete}
      </Text>
    );
  }

  const submit = async (event: SubmitEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (isSubmitting) return;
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
    if (result.subpartKey !== subpartKey || result.generationId !== generationId) {
      setStatus({ type: "warning", message: copy.changed });
      onSubmitted();
      return;
    }
    switch (result.verdict) {
      case "correct":
        setValue("");
        setStatus({ type: "success", message: copy.correct });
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
    onSubmitted();
  };

  return (
    <form onSubmit={(event) => void submit(event)}>
      <VStack gap={3}>
        <TextInput
          autoComplete="off"
          hasClear
          isRequired
          isDisabled={isSubmitting}
          label={label}
          onChange={(nextValue) => {
            setValue(nextValue);
            setStatus(undefined);
            idempotencyKey.current = null;
          }}
          {...(status ? { status } : {})}
          value={value}
          width="100%"
        />
        <HStack gap={3} wrap="wrap">
          <Button isLoading={isSubmitting} label={buttonLabel} type="submit" variant="primary" />
        </HStack>
      </VStack>
    </form>
  );
}

export default function AssignmentWorkspaceIsland({
  assignmentKey,
  answerKind,
  locale,
  courseRouteKey,
}: Props) {
  const copy = getMessages(locale).assignmentWorkspace;
  const [response, setResponse] = useState<AssignmentWorkspaceResponse | null>(null);
  const [ticket, setTicket] = useState<ChallengeTicket | null>(null);
  const [hasError, setHasError] = useState(false);
  const [isLoading, setIsLoading] = useState(true);
  const [isStarting, setIsStarting] = useState(false);
  const [isControlling, setIsControlling] = useState(false);
  const [confirmControl, setConfirmControl] = useState<{
    action: "stop" | "restart";
    instanceId: string;
  } | null>(null);
  const [isTicketLoading, setIsTicketLoading] = useState(false);
  const [rotationPending, setRotationPending] = useState(false);
  const [notice, setNotice] = useState("");
  const [pollRevision, setPollRevision] = useState(0);
  const pollAttempt = useRef(0);
  const polledState = useRef<AssignmentWorkspaceStatus["state"] | null>(null);
  const startIdempotencyKey = useRef<string | null>(null);
  const controlRequest = useRef<{
    action: "stop" | "restart";
    instanceId: string;
    idempotencyKey: string;
  } | null>(null);

  const workspace = response?.workspace ?? null;
  const currentGenerationId = workspace?.generationId;
  const downloads = response?.downloads ?? [];
  const answers = response?.answers ?? [];
  const status = response?.connection ?? null;
  const { isCompleted, isWorkspaceReady, showAnswerForms, label, canStart, statusVariant } =
    assignmentWorkspaceDisplayState(response, hasError, isLoading, copy);

  const applyWorkspace = useCallback((result: AssignmentWorkspaceResponse | null) => {
    setHasError(result === null);
    if (result) {
      setResponse(result);
      if (
        result.workspace.state !== "not_started" &&
        result.workspace.state !== "stopped" &&
        result.workspace.state !== "failed"
      ) {
        startIdempotencyKey.current = null;
      }
      if (controlRequest.current?.instanceId !== result.workspace.instanceId) {
        controlRequest.current = null;
      }
      setConfirmControl((current) =>
        current && current.instanceId === result.workspace.instanceId ? current : null,
      );
    }
  }, []);

  const refresh = useCallback(
    async (showLoading = true) => {
      if (showLoading) setIsLoading(true);
      const result = await loadAssignmentWorkspace(courseRouteKey, assignmentKey);
      applyWorkspace(result);
      if (showLoading) setIsLoading(false);
      return result;
    },
    [applyWorkspace, assignmentKey, courseRouteKey],
  );

  useEffect(() => {
    let active = true;
    void loadAssignmentWorkspace(courseRouteKey, assignmentKey).then((result) => {
      if (!active) return;
      applyWorkspace(result);
      setIsLoading(false);
    });
    return () => {
      active = false;
    };
  }, [applyWorkspace, assignmentKey, courseRouteKey]);

  useEffect(() => {
    const state = workspace?.state ?? null;
    if (!state || !pollingStates.has(state)) {
      pollAttempt.current = 0;
      polledState.current = state;
      return;
    }
    if (polledState.current !== state) {
      pollAttempt.current = 0;
      polledState.current = state;
    }

    let active = true;
    const delay = Math.min(2_000 * 2 ** pollAttempt.current, 10_000);
    const timeout = globalThis.setTimeout(() => {
      void loadAssignmentWorkspace(courseRouteKey, assignmentKey).then((result) => {
        if (!active) return;
        pollAttempt.current += 1;
        applyWorkspace(result);
        setPollRevision((value) => value + 1);
      });
    }, delay);
    return () => {
      active = false;
      globalThis.clearTimeout(timeout);
    };
  }, [applyWorkspace, assignmentKey, workspace?.state, courseRouteKey, pollRevision]);

  useEffect(() => {
    if (workspace?.state !== "ready" || !workspace.hasInstance) {
      setTicket(null);
      setRotationPending(false);
    }
    if (workspace?.state !== "ready" && workspace?.state !== "provisioning") {
      setConfirmControl(null);
    }
  }, [workspace?.hasInstance, workspace?.state]);

  const isConnectionReady =
    !hasError &&
    !isCompleted &&
    workspace?.state === "ready" &&
    workspace.hasInstance &&
    status?.challengeEnabled === true &&
    status.instanceState === "ready" &&
    status.connectionHost !== null &&
    status.connectionPort !== null;
  const examples = useMemo(
    () =>
      isConnectionReady && status.connectionHost && status.connectionPort
        ? challengeConnectionExamples(status.connectionHost, status.connectionPort)
        : [],
    [isConnectionReady, status],
  );

  const control = async (action: "stop" | "restart") => {
    const instanceId = workspace?.instanceId;
    if (!instanceId || isControlling) return;
    const request = controlRequest.current;
    const idempotencyKey =
      request?.action === action && request.instanceId === instanceId
        ? request.idempotencyKey
        : createWorkspaceIdempotencyKey();
    controlRequest.current = { action, instanceId, idempotencyKey };
    setIsControlling(true);
    setNotice("");
    const result = await controlAssignmentInstance(
      courseRouteKey,
      assignmentKey,
      action,
      instanceId,
      idempotencyKey,
    );
    if (result) {
      applyWorkspace(result);
      setTicket(null);
      announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
    } else {
      setNotice(action === "stop" ? copy.stopUnconfirmed : copy.restartUnconfirmed);
      await refresh(false);
    }
    setConfirmControl(null);
    setIsControlling(false);
  };

  const start = async () => {
    startIdempotencyKey.current ??= createWorkspaceIdempotencyKey();
    setIsStarting(true);
    setNotice("");
    const outcome = await startAssignmentWorkspace(
      courseRouteKey,
      assignmentKey,
      startIdempotencyKey.current,
    );
    if (outcome.status === "ok") {
      applyWorkspace(outcome.value);
      announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
    } else {
      if (outcome.status === "unavailable") applyWorkspace(null);
      setNotice(outcome.status === "rate_limited" ? copy.startRateLimited : copy.startUnconfirmed);
      await refresh(false);
    }
    setIsStarting(false);
  };

  const reveal = async () => {
    if (ticket) {
      setTicket(null);
      setNotice("");
      setRotationPending(false);
      return;
    }
    setIsTicketLoading(true);
    const revealed = await revealChallengeTicket(courseRouteKey, assignmentKey);
    setTicket(revealed);
    setNotice(revealed ? copy.ticketRevealed : copy.ticketUnavailable);
    setIsTicketLoading(false);
  };

  const copyTicket = async () => {
    if (!ticket) return;
    try {
      await navigator.clipboard.writeText(ticket.ticket);
      setNotice(copy.ticketCopied);
    } catch {
      setNotice(copy.copyBlocked);
    }
  };

  const rotate = async () => {
    if (!ticket) return;
    if (!rotationPending) {
      setRotationPending(true);
      setNotice(copy.confirmRotation);
      return;
    }
    setIsTicketLoading(true);
    const rotated = await rotateChallengeTicket(courseRouteKey, assignmentKey, ticket.generation);
    setTicket(rotated);
    setRotationPending(false);
    setNotice(rotated ? copy.ticketRotated : copy.rotationFailed);
    setIsTicketLoading(false);
  };

  const startLabel =
    workspace?.state === "stopped"
      ? workspace.hasInstance
        ? copy.restartLab
        : copy.prepareNewFiles
      : workspace?.state === "failed"
        ? copy.retry
        : workspace?.hasInstance
          ? copy.startLab
          : copy.prepareFiles;
  return (
    <AssignmentIsland
      eyebrow={copy.eyebrow}
      title={workspace?.hasInstance ? copy.labTitle : copy.filesTitle}
      description={
        isCompleted
          ? copy.completedDescription
          : workspace?.hasInstance
            ? copy.labDescription
            : copy.filesDescription
      }
      status={
        <HStack gap={2} vAlign="center">
          <StatusDot label={label} variant={statusVariant} />
          <Text type="supporting" color="secondary">
            {label}
          </Text>
        </HStack>
      }
    >
      <VStack gap={5}>
        {workspace?.hasInstance && !isCompleted && (
          <Text type="supporting" color="secondary">
            {copy.sharedEnvironmentWarning}
          </Text>
        )}

        <VStack gap={3}>
          {isCompleted ? null : hasError ? (
            <Text type="body" color="secondary">
              {copy.statusUnavailable}
            </Text>
          ) : workspace?.state === "failed" ? (
            <VStack gap={2}>
              <Text type="body">
                {failureMessage(workspace.failureCode, workspace.hasInstance, copy)}
              </Text>
              {workspace.supportReference && (
                <Text type="supporting" color="secondary">
                  {formatCopy(copy.supportReference, {
                    reference: workspace.supportReference,
                  })}
                </Text>
              )}
            </VStack>
          ) : workspace?.state === "not_started" ? (
            <Text type="body" color="secondary">
              {workspace.hasInstance ? copy.notStartedLab : copy.notStartedFiles}
            </Text>
          ) : workspace?.state === "stopped" ? (
            <Text type="body" color="secondary">
              {response?.progress.generationLocked
                ? copy.stoppedLocked
                : workspace.hasInstance
                  ? copy.stoppedLab
                  : copy.stoppedFiles}
            </Text>
          ) : workspace && workspace.state !== "ready" ? (
            <Text type="body" color="secondary">
              {label}
            </Text>
          ) : null}

          {workspace?.hasInstance && status && !isCompleted && (
            <VStack gap={2}>
              <Detail
                label={copy.destination}
                value={
                  isConnectionReady
                    ? `${status.connectionHost}:${status.connectionPort}`
                    : copy.destinationWhenReady
                }
              />
              <Detail
                label={copy.sessionLimits}
                value={formatCopy(copy.sessionLimitsValue, {
                  concurrent: status.maxConcurrentSessions,
                  duration: status.sessionDurationSeconds,
                  idle: status.idleTimeoutSeconds,
                })}
              />
              <Detail
                label={copy.byteLimits}
                value={formatCopy(copy.byteLimitsValue, {
                  input: formatBytes(status.maxInputBytes),
                  output: formatBytes(status.maxOutputBytes),
                })}
              />
              <Detail
                label={copy.admissions}
                value={
                  status.retryAt
                    ? formatCopy(copy.admissionsRetry, {
                        time: formatTimestamp(status.retryAt, locale),
                        hour: status.rollingHourLimit,
                      })
                    : formatCopy(copy.admissionsValue, {
                        remaining: status.remainingAdmissions,
                        hour: status.rollingHourLimit,
                      })
                }
              />
              <Detail
                label={copy.refillRate}
                value={formatRefillRate(
                  status.bucketCapacity,
                  status.refillTokens,
                  status.refillPeriodSeconds,
                  copy.refillRateValue,
                )}
              />
              {status.lastOutcome && (
                <Detail
                  label={copy.lastConnection}
                  value={`${connectionOutcomeLabel(status.lastOutcome, copy)}${status.lastOutcomeAt ? ` · ${formatTimestamp(status.lastOutcomeAt, locale)}` : ""}`}
                />
              )}
            </VStack>
          )}

          {workspace?.state === "ready" &&
            workspace.hasInstance &&
            !isCompleted &&
            !isConnectionReady && (
              <Text type="supporting" color="secondary">
                {copy.connectionDetailsUnavailable}
              </Text>
            )}

          <HStack gap={3} wrap="wrap">
            {canStart && (
              <Button
                isDisabled={isControlling}
                isLoading={isStarting || isControlling}
                label={startLabel}
                onClick={() => void start()}
                size="sm"
              />
            )}
            {!hasError &&
              (workspace?.state === "ready" || workspace?.state === "provisioning") &&
              workspace.instanceId && (
                <>
                  {!isCompleted &&
                    workspace.state === "ready" &&
                    response?.progress.generationLocked !== true && (
                      <Button
                        isDisabled={isControlling}
                        isLoading={isControlling && confirmControl?.action === "restart"}
                        label={
                          confirmControl?.action === "restart" &&
                          confirmControl.instanceId === workspace.instanceId
                            ? copy.confirmRestart
                            : copy.restartLab
                        }
                        onClick={() => {
                          if (
                            confirmControl?.action === "restart" &&
                            confirmControl.instanceId === workspace.instanceId
                          ) {
                            void control("restart");
                          } else {
                            setConfirmControl({
                              action: "restart",
                              instanceId: workspace.instanceId!,
                            });
                          }
                        }}
                        size="sm"
                        variant="secondary"
                      />
                    )}
                  <Button
                    isDisabled={isControlling}
                    isLoading={isControlling && confirmControl?.action === "stop"}
                    label={
                      confirmControl?.action === "stop" &&
                      confirmControl.instanceId === workspace.instanceId
                        ? copy.confirmStop
                        : copy.stopLab
                    }
                    onClick={() => {
                      if (
                        confirmControl?.action === "stop" &&
                        confirmControl.instanceId === workspace.instanceId
                      ) {
                        void control("stop");
                      } else {
                        setConfirmControl({
                          action: "stop",
                          instanceId: workspace.instanceId!,
                        });
                      }
                    }}
                    size="sm"
                    variant={confirmControl?.action === "stop" ? "destructive" : "secondary"}
                  />
                  {confirmControl && (
                    <Button
                      isDisabled={isControlling}
                      label={copy.cancelControl}
                      onClick={() => setConfirmControl(null)}
                      size="sm"
                      variant="ghost"
                    />
                  )}
                </>
              )}
            <Button
              isDisabled={isControlling}
              isLoading={isLoading}
              label={copy.refreshStatus}
              onClick={() => void refresh()}
              size="sm"
              variant="secondary"
            />
            {isConnectionReady && (
              <Button
                isLoading={isTicketLoading}
                label={ticket ? copy.hideTicket : copy.revealTicket}
                onClick={() => void reveal()}
                size="sm"
                variant="secondary"
              />
            )}
          </HStack>
          {confirmControl && (
            <Text type="supporting" color="secondary">
              {confirmControl.action === "stop"
                ? copy.confirmStopMessage
                : copy.confirmRestartMessage}
            </Text>
          )}
          {workspace?.hasInstance && (
            <Text type="supporting" color="secondary">
              {copy.instanceLifetime}
            </Text>
          )}
        </VStack>

        {isWorkspaceReady && downloads.length > 0 && (
          <VStack gap={3}>
            <Heading level={4}>{copy.generatedFiles}</Heading>
            {downloads.map((download) => (
              <HStack gap={3} key={download.outputId} vAlign="center">
                <StackItem size="fill">
                  <VStack gap={0.5}>
                    <Text type="body" weight="medium">
                      {download.downloadName}
                    </Text>
                    <Text type="supporting" color="secondary">
                      {download.mediaType} · {formatBytes(download.sizeBytes)}
                    </Text>
                  </VStack>
                </StackItem>
                <StackItem size="static">
                  <Button
                    href={download.href}
                    label={formatCopy(copy.downloadFile, {
                      filename: download.downloadName,
                    })}
                    size="sm"
                    variant="secondary"
                  >
                    {copy.downloadButton}
                  </Button>
                </StackItem>
              </HStack>
            ))}
          </VStack>
        )}

        {showAnswerForms && currentGenerationId && (
          <VStack gap={3}>
            {answers.map((answer) => {
              const label = answerKind === "flag" ? copy.answer.flagLabel : copy.answer.answerLabel;
              return (
                <AnswerForm
                  key={`${currentGenerationId}:${answer.subpartKey}`}
                  assignmentKey={assignmentKey}
                  courseRouteKey={courseRouteKey}
                  generationId={currentGenerationId}
                  subpartKey={answer.subpartKey}
                  label={
                    answers.length === 1
                      ? label
                      : formatCopy(copy.answer.stageLabel, {
                          label,
                          stage: answer.subpartKey,
                        })
                  }
                  buttonLabel={
                    answerKind === "flag" ? copy.answer.submitFlag : copy.answer.submitAnswer
                  }
                  completed={answer.completed}
                  copy={copy.answer}
                  onSubmitted={() => {
                    announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
                    void refresh(false);
                  }}
                />
              );
            })}
          </VStack>
        )}

        {isWorkspaceReady && !workspace?.hasInstance && downloads.length === 0 && (
          <Text type="supporting" color="secondary">
            {copy.downloadsUnavailable}
          </Text>
        )}

        {ticket && isConnectionReady && (
          <VStack gap={3}>
            <Heading level={4}>{copy.accountTicket}</Heading>
            <Text type="code" className="challenge-ticket-value">
              {ticket.ticket}
            </Text>
            <HStack gap={3} wrap="wrap">
              <Button label={copy.copyTicket} onClick={() => void copyTicket()} size="sm" />
              <Button
                isLoading={isTicketLoading}
                label={rotationPending ? copy.confirmRotationButton : copy.rotateTicket}
                onClick={() => void rotate()}
                size="sm"
                variant={rotationPending ? "destructive" : "secondary"}
              />
              {rotationPending && (
                <Button
                  label={copy.cancelRotation}
                  onClick={() => {
                    setRotationPending(false);
                    setNotice("");
                  }}
                  size="sm"
                  variant="ghost"
                />
              )}
            </HStack>
            <Text type="supporting" color="secondary">
              {formatCopy(copy.ticketGeneration, {
                generation: ticket.generation,
              })}
            </Text>
          </VStack>
        )}

        {notice && (
          <Text type="supporting" color="secondary">
            {notice}
          </Text>
        )}

        {isConnectionReady && (
          <VStack gap={4}>
            <Heading level={4}>{copy.connectionExamples}</Heading>
            <Text type="supporting" color="secondary">
              {copy.connectionExamplesIntro}
            </Text>
            {examples.map((example) => (
              <VStack gap={2} key={example.label}>
                <Text type="body" weight="medium">
                  {example.label}
                </Text>
                <pre className="challenge-connection-command">
                  <code>{example.command}</code>
                </pre>
                <Text type="supporting" color="secondary">
                  {copy.connectionExampleNotes[example.note]}
                </Text>
              </VStack>
            ))}
            <VStack gap={2}>
              <Heading level={5}>{copy.connectionErrorsHeading}</Heading>
              <Table className="challenge-connection-errors" density="compact" dividers="rows">
                <TableBody>
                  {connectionErrorRows(copy).map((error) => (
                    <TableRow key={error.code}>
                      <TableCell>
                        <Text size="xsm" type="code">
                          {error.code}
                        </Text>
                      </TableCell>
                      <TableCell>
                        <Text color="secondary" size="xsm">
                          {error.description}
                        </Text>
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            </VStack>
          </VStack>
        )}
      </VStack>
    </AssignmentIsland>
  );
}
