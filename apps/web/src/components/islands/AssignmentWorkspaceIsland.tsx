import { useCallback, useEffect, useReducer, useRef, useState } from "react";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Text } from "@astryxdesign/core/Text";
import {
  controlAssignmentInstance,
  createWorkspaceIdempotencyKey,
  loadAssignmentWorkspace,
  revealChallengeTicket,
  rotateChallengeTicket,
  startAssignmentWorkspace,
  type InstanceAction,
} from "../../lib/assignment-workspace/client";
import type {
  AssignmentWorkspaceAnswerResponse,
  AssignmentWorkspaceResponse,
} from "../../lib/assignment-workspace/contract";
import {
  assignmentWorkspaceDisplayState,
  assignmentWorkspaceSubmissionFeedback,
  completedSubparts,
  failureMessage,
  formatCopy,
  startLabel,
  type AnswerKind,
} from "../../lib/assignment-workspace/display";
import { announceAssignmentWorkspaceChanged } from "../../lib/assignment-workspace/events";
import {
  worksheetMatchesAnswers,
  type AssignmentWorksheetDefinition,
} from "../../lib/assignment-workspace/worksheet";
import {
  initialWorkspaceState,
  workspaceReducer,
} from "../../lib/assignment-workspace/workspace-state";
import type { RequestOutcome } from "../../lib/http/json-request";
import { getMessages, type Locale } from "../../lib/i18n";
import type { CourseRouteKey } from "../../lib/learning/identifiers";
import AssignmentAnswerForm, { type AnswerAvailability } from "./AssignmentAnswerForm";
import AssignmentIsland from "./AssignmentIsland";
import AssignmentWorksheet from "./AssignmentWorksheet";
import ChallengeTicketPanel from "./workspace/ChallengeTicketPanel";
import ConnectionExamples from "./workspace/ConnectionExamples";
import ConnectionLimits from "./workspace/ConnectionLimits";
import WorkspaceDownloads from "./workspace/WorkspaceDownloads";
import { useAnnounceWhenShown } from "./workspace/useAnnounceWhenShown";
import { useWorkspacePolling } from "./workspace/useWorkspacePolling";

interface Props {
  assignmentKey: string;
  answerKind: AnswerKind;
  locale: Locale;
  courseRouteKey: CourseRouteKey;
  worksheet?: AssignmentWorksheetDefinition;
}

type WorkspaceOutcome = RequestOutcome<AssignmentWorkspaceResponse>;

export default function AssignmentWorkspaceIsland({
  assignmentKey,
  answerKind,
  locale,
  courseRouteKey,
  worksheet,
}: Props) {
  const copy = getMessages(locale).assignmentWorkspace;
  const [{ response, isUnavailable, request, confirmation, ticket }, dispatch] = useReducer(
    workspaceReducer,
    initialWorkspaceState,
  );
  // Confirmed verdicts survive form removal and overlapping workspace refreshes.
  const [submissions, setSubmissions] = useState<AssignmentWorkspaceAnswerResponse[]>([]);
  const [notice, setNotice] = useState("");
  // A retried start or instance control reuses its key until the server confirms it.
  const startIdempotencyKey = useRef<string | null>(null);
  const controlRequest = useRef<{
    action: InstanceAction;
    instanceId: string;
    idempotencyKey: string;
  } | null>(null);

  const workspace = response?.workspace ?? null;
  const currentGenerationId = workspace?.generationId;
  const answers = response?.answers ?? [];
  const downloads = response?.downloads ?? [];
  const status = response?.connection ?? null;
  const isIdle = request.kind === "idle";
  const { isCompleted, isWorkspaceReady, showAnswerForms, label, canStart, statusVariant } =
    assignmentWorkspaceDisplayState(response, isUnavailable, request.kind === "refreshing", copy);
  const submissionFeedback = assignmentWorkspaceSubmissionFeedback(
    response,
    submissions.at(-1) ?? null,
    answerKind,
    copy,
  );
  const worksheetMatches = !worksheet || worksheetMatchesAnswers(worksheet, answers);
  const showWorksheetMismatch = Boolean(worksheet) && isWorkspaceReady && !worksheetMatches;
  useAnnounceWhenShown(
    submissionFeedback
      ? [submissionFeedback.title, submissionFeedback.description].filter(Boolean).join(". ")
      : null,
    "polite",
  );
  useAnnounceWhenShown(showWorksheetMismatch ? copy.worksheet.mismatch : null, "assertive");
  const completed = completedSubparts(answers, submissions, currentGenerationId);
  const answerAvailability: AnswerAvailability = isUnavailable
    ? { state: "disabled", reason: copy.statusUnavailable }
    : !isWorkspaceReady || !currentGenerationId
      ? { state: "disabled", reason: copy.worksheet.prepareFirst }
      : !worksheetMatches
        ? { state: "disabled", reason: copy.worksheet.mismatch }
        : { state: "ready", generationId: currentGenerationId };
  const connection =
    status &&
    !isUnavailable &&
    !isCompleted &&
    workspace?.state === "ready" &&
    workspace.hasInstance &&
    status.challengeEnabled &&
    status.instanceState === "ready" &&
    status.connectionHost !== null &&
    status.connectionPort !== null
      ? { host: status.connectionHost, port: status.connectionPort }
      : null;

  const load = useCallback(
    () => loadAssignmentWorkspace(courseRouteKey, assignmentKey),
    [assignmentKey, courseRouteKey],
  );

  /** Loads apply every outcome; mutations apply only a confirmed workspace, then reload. */
  const applyOutcome = useCallback((outcome: WorkspaceOutcome) => {
    if (outcome.status === "unavailable") dispatch({ type: "unavailable" });
    if (outcome.status !== "ok") return;
    const { state, instanceId } = outcome.value.workspace;
    if (state !== "not_started" && state !== "stopped" && state !== "failed") {
      startIdempotencyKey.current = null;
    }
    if (controlRequest.current?.instanceId !== instanceId) controlRequest.current = null;
    dispatch({ type: "loaded", response: outcome.value });
  }, []);

  const reload = useCallback(async () => applyOutcome(await load()), [applyOutcome, load]);

  useEffect(() => {
    let active = true;
    void load().then((outcome) => {
      if (!active) return;
      applyOutcome(outcome);
      dispatch({ type: "requestFinished" });
    });
    return () => {
      active = false;
    };
  }, [applyOutcome, load]);

  useWorkspacePolling(workspace?.state ?? null, load, applyOutcome);

  const refresh = async () => {
    dispatch({ type: "requested", request: { kind: "refreshing" } });
    await reload();
    dispatch({ type: "requestFinished" });
  };

  const start = async () => {
    if (!isIdle) return;
    startIdempotencyKey.current ??= createWorkspaceIdempotencyKey();
    dispatch({ type: "requested", request: { kind: "starting" } });
    setNotice("");
    const outcome = await startAssignmentWorkspace(
      courseRouteKey,
      assignmentKey,
      startIdempotencyKey.current,
    );
    if (outcome.status === "ok") {
      applyOutcome(outcome);
      announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
    } else {
      setNotice(outcome.status === "rate_limited" ? copy.startRateLimited : copy.startUnconfirmed);
      await reload();
    }
    dispatch({ type: "requestFinished" });
  };

  const control = async (action: InstanceAction, instanceId: string) => {
    if (!isIdle) return;
    const previous = controlRequest.current;
    const idempotencyKey =
      previous?.action === action && previous.instanceId === instanceId
        ? previous.idempotencyKey
        : createWorkspaceIdempotencyKey();
    controlRequest.current = { action, instanceId, idempotencyKey };
    dispatch({ type: "requested", request: { kind: "controlling", action } });
    setNotice("");
    const outcome = await controlAssignmentInstance(
      courseRouteKey,
      assignmentKey,
      action,
      instanceId,
      idempotencyKey,
    );
    if (outcome.status === "ok") {
      applyOutcome(outcome);
      dispatch({ type: "ticketHidden" });
      announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
    } else {
      setNotice(action === "stop" ? copy.stopUnconfirmed : copy.restartUnconfirmed);
      await reload();
    }
    dispatch({ type: "confirmationCancelled" });
    dispatch({ type: "requestFinished" });
  };

  /** Stop and restart act on the second click, for the instance the first click saw. */
  const requestControl = (action: InstanceAction, instanceId: string) => {
    if (confirmation?.action === action && confirmation.instanceId === instanceId) {
      void control(action, instanceId);
    } else {
      dispatch({ type: "confirming", action, instanceId });
    }
  };

  const toggleTicket = async () => {
    if (ticket.kind === "shown") {
      dispatch({ type: "ticketHidden" });
      setNotice("");
      return;
    }
    if (ticket.kind === "revealing") return;
    dispatch({ type: "ticketRequested" });
    const outcome = await revealChallengeTicket(courseRouteKey, assignmentKey);
    if (outcome.status === "ok") {
      dispatch({ type: "ticketShown", ticket: outcome.value });
      setNotice(copy.ticketRevealed);
    } else {
      dispatch({ type: "ticketHidden" });
      setNotice(copy.ticketUnavailable);
    }
  };

  const copyTicket = async () => {
    if (ticket.kind !== "shown") return;
    try {
      await navigator.clipboard.writeText(ticket.ticket.ticket);
      setNotice(copy.ticketCopied);
    } catch {
      setNotice(copy.copyBlocked);
    }
  };

  const rotateTicket = async () => {
    if (ticket.kind !== "shown" || ticket.rotation === "rotating") return;
    if (ticket.rotation === "idle") {
      dispatch({ type: "rotation", rotation: "confirming" });
      setNotice(copy.confirmRotation);
      return;
    }
    dispatch({ type: "rotation", rotation: "rotating" });
    const outcome = await rotateChallengeTicket(
      courseRouteKey,
      assignmentKey,
      ticket.ticket.generation,
    );
    if (outcome.status === "ok") {
      dispatch({ type: "ticketShown", ticket: outcome.value });
      setNotice(copy.ticketRotated);
    } else {
      dispatch({ type: "ticketHidden" });
      setNotice(copy.rotationFailed);
    }
  };

  const onAnswerSubmitted = (result?: AssignmentWorkspaceAnswerResponse) => {
    if (result) {
      setSubmissions((current) => [
        ...current.filter(
          (submission) =>
            submission.generationId === result.generationId &&
            submission.subpartKey !== result.subpartKey,
        ),
        result,
      ]);
    }
    announceAssignmentWorkspaceChanged(courseRouteKey, assignmentKey);
    void reload();
  };

  const controllableInstanceId =
    !isUnavailable && (workspace?.state === "ready" || workspace?.state === "provisioning")
      ? workspace.instanceId
      : null;
  const isConfirming = (action: InstanceAction) =>
    confirmation?.action === action && confirmation.instanceId === controllableInstanceId;
  const isControlling = request.kind === "controlling";

  return (
    <AssignmentIsland
      title={worksheet?.title ?? (workspace?.hasInstance ? copy.labTitle : copy.filesTitle)}
      description={
        worksheet?.description ??
        (isCompleted
          ? copy.completedDescription
          : workspace?.hasInstance
            ? copy.labDescription
            : copy.filesDescription)
      }
      status={
        <HStack className="assignment-workspace-status" gap={2} vAlign="center">
          <StatusDot label={label} variant={statusVariant} />
          <Text type="supporting" color="secondary">
            {label}
          </Text>
        </HStack>
      }
    >
      <VStack gap={5}>
        {submissionFeedback && <Banner status="success" {...submissionFeedback} />}
        {workspace?.hasInstance && !isCompleted && (
          <Text type="supporting" color="secondary">
            {copy.sharedEnvironmentWarning}
          </Text>
        )}

        <VStack gap={3}>
          {isCompleted ? null : isUnavailable ? (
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
                  {formatCopy(copy.supportReference, { reference: workspace.supportReference })}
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
            <ConnectionLimits
              status={status}
              isConnectionReady={connection !== null}
              copy={copy}
              locale={locale}
            />
          )}

          {workspace?.state === "ready" && workspace.hasInstance && !isCompleted && !connection && (
            <Text type="supporting" color="secondary">
              {copy.connectionDetailsUnavailable}
            </Text>
          )}

          <HStack gap={3} wrap="wrap">
            {canStart && (
              <Button
                isDisabled={!isIdle}
                isLoading={request.kind === "starting"}
                label={startLabel(workspace, copy)}
                onClick={() => void start()}
                size="sm"
              />
            )}
            {controllableInstanceId && (
              <>
                {!isCompleted &&
                  workspace?.state === "ready" &&
                  response?.progress.generationLocked !== true && (
                    <Button
                      isDisabled={!isIdle}
                      isLoading={isControlling && request.action === "restart"}
                      label={isConfirming("restart") ? copy.confirmRestart : copy.restartLab}
                      onClick={() => requestControl("restart", controllableInstanceId)}
                      size="sm"
                      variant="secondary"
                    />
                  )}
                <Button
                  isDisabled={!isIdle}
                  isLoading={isControlling && request.action === "stop"}
                  label={isConfirming("stop") ? copy.confirmStop : copy.stopLab}
                  onClick={() => requestControl("stop", controllableInstanceId)}
                  size="sm"
                  variant={confirmation?.action === "stop" ? "destructive" : "secondary"}
                />
                {confirmation && (
                  <Button
                    isDisabled={!isIdle}
                    label={copy.cancelControl}
                    onClick={() => dispatch({ type: "confirmationCancelled" })}
                    size="sm"
                    variant="ghost"
                  />
                )}
              </>
            )}
            <Button
              isDisabled={!isIdle}
              isLoading={request.kind === "refreshing"}
              label={copy.refreshStatus}
              onClick={() => void refresh()}
              size="sm"
              variant="secondary"
            />
            {connection && (
              <Button
                isLoading={ticket.kind === "revealing"}
                label={ticket.kind === "shown" ? copy.hideTicket : copy.revealTicket}
                onClick={() => void toggleTicket()}
                size="sm"
                variant="secondary"
              />
            )}
          </HStack>
          {confirmation && (
            <Text type="supporting" color="secondary">
              {confirmation.action === "stop"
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
          <WorkspaceDownloads downloads={downloads} copy={copy} />
        )}

        {worksheet && (
          <VStack gap={3}>
            {showWorksheetMismatch && <Banner status="warning" title={copy.worksheet.mismatch} />}
            <AssignmentWorksheet
              worksheet={worksheet}
              locale={locale}
              {...(response && !isUnavailable && worksheetMatches
                ? { completedSubparts: completed }
                : {})}
              renderAnswer={(question) => (
                <AssignmentAnswerForm
                  key={`${currentGenerationId}:${question.subpartKey}`}
                  assignmentKey={assignmentKey}
                  courseRouteKey={courseRouteKey}
                  availability={answerAvailability}
                  subpartKey={question.subpartKey}
                  label={question.question}
                  buttonLabel={copy.worksheet.checkAnswer}
                  completed={completed.includes(question.subpartKey)}
                  question={question}
                  copy={copy.answer}
                  onSubmitted={onAnswerSubmitted}
                />
              )}
            />
          </VStack>
        )}

        {!worksheet && showAnswerForms && currentGenerationId && (
          <VStack gap={3}>
            {answers.map((answer) => {
              const answerLabel =
                answerKind === "flag" ? copy.answer.flagLabel : copy.answer.answerLabel;
              return (
                <AssignmentAnswerForm
                  key={`${currentGenerationId}:${answer.subpartKey}`}
                  assignmentKey={assignmentKey}
                  courseRouteKey={courseRouteKey}
                  availability={answerAvailability}
                  subpartKey={answer.subpartKey}
                  label={
                    answers.length === 1
                      ? answerLabel
                      : formatCopy(copy.answer.stageLabel, {
                          label: answerLabel,
                          stage: answer.subpartKey,
                        })
                  }
                  buttonLabel={
                    answerKind === "flag" ? copy.answer.submitFlag : copy.answer.submitAnswer
                  }
                  completed={completed.includes(answer.subpartKey)}
                  copy={copy.answer}
                  onSubmitted={onAnswerSubmitted}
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

        {ticket.kind === "shown" && connection && (
          <ChallengeTicketPanel
            ticket={ticket.ticket}
            rotation={ticket.rotation}
            copy={copy}
            onCopy={() => void copyTicket()}
            onRotate={() => void rotateTicket()}
            onCancelRotation={() => {
              dispatch({ type: "rotation", rotation: "idle" });
              setNotice("");
            }}
          />
        )}

        {notice && (
          <Text type="supporting" color="secondary">
            {notice}
          </Text>
        )}

        {connection && (
          <ConnectionExamples host={connection.host} port={connection.port} copy={copy} />
        )}
      </VStack>
    </AssignmentIsland>
  );
}
