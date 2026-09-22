import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Button } from "@astryxdesign/core/Button";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Heading, Text } from "@astryxdesign/core/Text";
import {
  createLabIdempotencyKey,
  loadChallengeConnection,
  revealChallengeTicket,
  rotateChallengeTicket,
  startChallengeLab,
} from "../../lib/challenge-connection/client";
import { challengeConnectionExamples } from "../../lib/challenge-connection/examples";
import type {
  AssignmentLabStatus,
  ChallengeConnectionResponse,
  ChallengeTicket,
} from "../../lib/challenge-connection/contract";
import type { CourseOfferingKey } from "../../lib/learning/identifiers";
import AssignmentIsland from "./AssignmentIsland";

interface Props {
  assignmentKey: string;
  offeringKey: CourseOfferingKey;
}

const pollingStates = new Set<AssignmentLabStatus["state"]>([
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

function labLabel(lab: AssignmentLabStatus | null, hasError: boolean): string {
  if (hasError) return "Unavailable";
  if (!lab) return "Loading";
  switch (lab.state) {
    case "not_started":
      return "Not started";
    case "building":
      return "Preparing lab files…";
    case "waiting_for_capacity":
      return "Waiting for lab capacity…";
    case "provisioning":
      return "Starting lab environment…";
    case "ready":
      return "Ready";
    case "stopping":
      return "Stopping lab…";
    case "stopped":
      return "Stopped";
    case "failed":
      return "Failed";
  }
}

function failureMessage(code: string | null): string {
  switch (code) {
    case "artifact_build_failed":
      return "The lab files could not be prepared.";
    case "vm_provision_failed":
      return "The lab environment could not be started.";
    default:
      return "The lab could not be started.";
  }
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

export default function ChallengeConnectionIsland({ assignmentKey, offeringKey }: Props) {
  const [workspace, setWorkspace] = useState<ChallengeConnectionResponse | null>(null);
  const [ticket, setTicket] = useState<ChallengeTicket | null>(null);
  const [hasError, setHasError] = useState(false);
  const [isLoading, setIsLoading] = useState(true);
  const [isStarting, setIsStarting] = useState(false);
  const [isTicketLoading, setIsTicketLoading] = useState(false);
  const [rotationPending, setRotationPending] = useState(false);
  const [notice, setNotice] = useState("");
  const [pollRevision, setPollRevision] = useState(0);
  const pollAttempt = useRef(0);
  const polledState = useRef<AssignmentLabStatus["state"] | null>(null);
  const startIdempotencyKey = useRef<string | null>(null);

  const lab = workspace?.lab ?? null;
  const status = workspace?.status ?? null;

  const applyWorkspace = useCallback((result: ChallengeConnectionResponse | null) => {
    setHasError(result === null);
    if (result) {
      setWorkspace(result);
      if (
        result.lab.state !== "not_started" &&
        result.lab.state !== "stopped" &&
        result.lab.state !== "failed"
      ) {
        startIdempotencyKey.current = null;
      }
    }
  }, []);

  const refresh = useCallback(
    async (showLoading = true) => {
      if (showLoading) setIsLoading(true);
      const result = await loadChallengeConnection(offeringKey, assignmentKey);
      applyWorkspace(result);
      if (showLoading) setIsLoading(false);
      return result;
    },
    [applyWorkspace, assignmentKey, offeringKey],
  );

  useEffect(() => {
    let active = true;
    void loadChallengeConnection(offeringKey, assignmentKey).then((result) => {
      if (!active) return;
      applyWorkspace(result);
      setIsLoading(false);
    });
    return () => {
      active = false;
    };
  }, [applyWorkspace, assignmentKey, offeringKey]);

  useEffect(() => {
    const state = lab?.state ?? null;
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
      void loadChallengeConnection(offeringKey, assignmentKey).then((result) => {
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
  }, [applyWorkspace, assignmentKey, lab?.state, offeringKey, pollRevision]);

  useEffect(() => {
    if (lab?.state !== "ready") {
      setTicket(null);
      setRotationPending(false);
    }
  }, [lab?.state]);

  const isReady =
    !hasError &&
    lab?.state === "ready" &&
    status?.challengeEnabled === true &&
    status.vmState === "ready" &&
    status.connectionHost !== null &&
    status.connectionPort !== null;
  const label = isLoading ? "Loading" : labLabel(lab, hasError);
  const examples = useMemo(
    () =>
      isReady && status.connectionHost && status.connectionPort
        ? challengeConnectionExamples(status.connectionHost, status.connectionPort)
        : [],
    [isReady, status],
  );

  const start = async () => {
    startIdempotencyKey.current ??= createLabIdempotencyKey();
    setIsStarting(true);
    setNotice("");
    const result = await startChallengeLab(offeringKey, assignmentKey, startIdempotencyKey.current);
    applyWorkspace(result);
    if (!result) {
      setNotice("The start request could not be confirmed. Checking the lab status again.");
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
    const revealed = await revealChallengeTicket(offeringKey, assignmentKey);
    setTicket(revealed);
    setNotice(revealed ? "Ticket revealed only in this page session." : "Ticket unavailable.");
    setIsTicketLoading(false);
  };

  const copyTicket = async () => {
    if (!ticket) return;
    try {
      await navigator.clipboard.writeText(ticket.ticket);
      setNotice("Ticket copied. It was not added to the command examples.");
    } catch {
      setNotice("Copy was blocked by the browser. Select the ticket manually.");
    }
  };

  const rotate = async () => {
    if (!ticket) return;
    if (!rotationPending) {
      setRotationPending(true);
      setNotice(
        "Confirm rotation below. Existing challenge sessions will close; budgets do not reset.",
      );
      return;
    }
    setIsTicketLoading(true);
    const rotated = await rotateChallengeTicket(offeringKey, assignmentKey, ticket.generation);
    setTicket(rotated);
    setRotationPending(false);
    setNotice(rotated ? "Ticket rotated. Existing sessions are closing." : "Rotation failed.");
    setIsTicketLoading(false);
  };

  const startLabel =
    lab?.state === "stopped" ? "Start new lab" : lab?.state === "failed" ? "Retry" : "Start lab";
  const canStart =
    !hasError &&
    (lab?.state === "not_started" || lab?.state === "stopped" || lab?.state === "failed");
  const statusVariant = isReady
    ? "success"
    : hasError || lab?.state === "failed"
      ? "error"
      : "neutral";

  return (
    <AssignmentIsland
      eyebrow="Remote challenge"
      title="Challenge connection"
      description="Start and connect to your assignment container through the shared ingress endpoint."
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
        <Text type="supporting" color="secondary">
          This disposable challenge container runs on a teaching VM shared with other students. It
          is not a dedicated virtual machine. Do not enter personal credentials, secrets, or
          sensitive data.
        </Text>

        <VStack gap={3}>
          {hasError ? (
            <Text type="body" color="secondary">
              Lab status is temporarily unavailable. Refreshing does not start a lab or consume
              capacity.
            </Text>
          ) : lab?.state === "failed" ? (
            <VStack gap={2}>
              <Text type="body">{failureMessage(lab.failureCode)}</Text>
              {lab.supportReference && (
                <Text type="supporting" color="secondary">
                  Support reference: {lab.supportReference}
                </Text>
              )}
            </VStack>
          ) : lab?.state === "not_started" ? (
            <Text type="body" color="secondary">
              Start the lab when you are ready. Preparing the files and environment can take a few
              minutes.
            </Text>
          ) : lab?.state === "stopped" ? (
            <Text type="body" color="secondary">
              This lab has stopped or expired. Start a new lab to continue.
            </Text>
          ) : lab && lab.state !== "ready" ? (
            <Text type="body" color="secondary">
              {label}
            </Text>
          ) : null}

          {status && (
            <VStack gap={2}>
              <Detail
                label="Destination"
                value={
                  isReady
                    ? `${status.connectionHost}:${status.connectionPort}`
                    : "Available when the environment is ready"
                }
              />
              <Detail
                label="Session limits"
                value={`${status.maxConcurrentSessions} concurrent · ${status.sessionDurationSeconds}s maximum · ${status.idleTimeoutSeconds}s idle`}
              />
              <Detail
                label="Byte limits"
                value={`${formatBytes(status.maxInputBytes)} in · ${formatBytes(status.maxOutputBytes)} out`}
              />
              <Detail
                label="Admissions"
                value={
                  status.retryAt
                    ? `${status.remainingAdmissions} remaining · retry after ${new Date(status.retryAt).toLocaleString()}`
                    : `${status.remainingAdmissions} remaining in the active window`
                }
              />
              {status.lastOutcome && (
                <Detail
                  label="Last connection"
                  value={`${status.lastOutcome}${status.lastOutcomeAt ? ` · ${new Date(status.lastOutcomeAt).toLocaleString()}` : ""}`}
                />
              )}
            </VStack>
          )}

          {lab?.state === "ready" && !isReady && (
            <Text type="supporting" color="secondary">
              The lab is ready, but connection details are temporarily unavailable.
            </Text>
          )}

          <HStack gap={3} wrap="wrap">
            {canStart && (
              <Button
                isLoading={isStarting}
                label={startLabel}
                onClick={() => void start()}
                size="sm"
              />
            )}
            <Button
              isLoading={isLoading}
              label="Refresh status"
              onClick={() => void refresh()}
              size="sm"
              variant="secondary"
            />
            {isReady && (
              <Button
                isLoading={isTicketLoading}
                label={ticket ? "Hide ticket" : "Reveal ticket"}
                onClick={() => void reveal()}
                size="sm"
                variant="secondary"
              />
            )}
          </HStack>
        </VStack>

        {ticket && isReady && (
          <VStack gap={3}>
            <Heading level={4}>Reusable account ticket</Heading>
            <Text type="code" className="challenge-ticket-value">
              {ticket.ticket}
            </Text>
            <HStack gap={3} wrap="wrap">
              <Button label="Copy ticket" onClick={() => void copyTicket()} size="sm" />
              <Button
                isLoading={isTicketLoading}
                label={rotationPending ? "Confirm rotation" : "Rotate ticket"}
                onClick={() => void rotate()}
                size="sm"
                variant={rotationPending ? "destructive" : "secondary"}
              />
              {rotationPending && (
                <Button
                  label="Cancel rotation"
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
              Generation {ticket.generation}. The ticket is held only in this island's memory; hide
              it when finished.
            </Text>
          </VStack>
        )}

        {notice && (
          <Text type="supporting" color="secondary">
            {notice}
          </Text>
        )}

        {isReady && (
          <VStack gap={4}>
            <Heading level={4}>Connection examples</Heading>
            <Text type="supporting" color="secondary">
              First set AINIGMA_TICKET in your shell. The examples intentionally keep the secret out
              of URLs and command text.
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
                  {example.note}
                </Text>
              </VStack>
            ))}
          </VStack>
        )}

        <Text type="supporting" color="secondary">
          Deadline or assignment completion stops the container and its connections. Inactivity may
          close the instance as well.
        </Text>
      </VStack>
    </AssignmentIsland>
  );
}
