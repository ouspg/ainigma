import { useEffect, useMemo, useState } from "react";
import { Button } from "@astryxdesign/core/Button";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Heading, Text } from "@astryxdesign/core/Text";
import {
  loadChallengeConnection,
  revealChallengeTicket,
  rotateChallengeTicket,
} from "../../lib/challenge-connection/client";
import { challengeConnectionExamples } from "../../lib/challenge-connection/examples";
import type {
  ChallengeConnectionStatus,
  ChallengeTicket,
} from "../../lib/challenge-connection/contract";
import type { CourseOfferingKey } from "../../lib/learning/identifiers";
import AssignmentIsland from "./AssignmentIsland";

interface Props {
  assignmentKey: string;
  offeringKey: CourseOfferingKey;
}

function formatBytes(value: number): string {
  if (value < 1024) return `${value} B`;
  if (value < 1024 * 1024) return `${Math.floor(value / 1024)} KiB`;
  return `${Math.floor(value / (1024 * 1024))} MiB`;
}

function connectionLabel(
  status: ChallengeConnectionStatus | null,
  hasError: boolean,
): string {
  if (hasError) return "Unavailable";
  if (!status) return "No environment";
  if (!status.challengeEnabled) return "Disabled";
  switch (status.vmState) {
    case "ready":
      return status.connectionHost && status.connectionPort
        ? "Ready"
        : "Unavailable";
    case "provisioning":
      return "Starting";
    case "cleanup_pending":
      return "Closing";
    case "stopped":
      return "Stopped";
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

export default function ChallengeConnectionIsland({
  assignmentKey,
  offeringKey,
}: Props) {
  const [status, setStatus] = useState<ChallengeConnectionStatus | null>(null);
  const [ticket, setTicket] = useState<ChallengeTicket | null>(null);
  const [hasError, setHasError] = useState(false);
  const [isLoading, setIsLoading] = useState(true);
  const [isTicketLoading, setIsTicketLoading] = useState(false);
  const [rotationPending, setRotationPending] = useState(false);
  const [notice, setNotice] = useState("");

  const refresh = async () => {
    setIsLoading(true);
    const result = await loadChallengeConnection(offeringKey, assignmentKey);
    setHasError(result === null);
    setStatus(result?.status ?? null);
    setIsLoading(false);
  };

  useEffect(() => {
    let active = true;
    void loadChallengeConnection(offeringKey, assignmentKey).then((result) => {
      if (!active) return;
      setHasError(result === null);
      setStatus(result?.status ?? null);
      setIsLoading(false);
    });
    return () => {
      active = false;
    };
  }, [assignmentKey, offeringKey]);

  const label = isLoading ? "Loading" : connectionLabel(status, hasError);
  const isReady =
    status?.challengeEnabled === true &&
    status.vmState === "ready" &&
    status.connectionHost !== null &&
    status.connectionPort !== null;
  const examples = useMemo(
    () =>
      isReady && status.connectionHost && status.connectionPort
        ? challengeConnectionExamples(
            status.connectionHost,
            status.connectionPort,
          )
        : [],
    [isReady, status],
  );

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
    setNotice(
      revealed
        ? "Ticket revealed only in this page session."
        : "Ticket unavailable.",
    );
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
    const rotated = await rotateChallengeTicket(
      offeringKey,
      assignmentKey,
      ticket.generation,
    );
    setTicket(rotated);
    setRotationPending(false);
    setNotice(
      rotated
        ? "Ticket rotated. Existing sessions are closing."
        : "Rotation failed.",
    );
    setIsTicketLoading(false);
  };

  return (
    <AssignmentIsland
      eyebrow="Remote challenge"
      title="Challenge connection"
      description="Connect to your assignment container through the shared ingress endpoint."
      status={
        <HStack gap={2} vAlign="center">
          <StatusDot
            label={label}
            variant={isReady ? "success" : hasError ? "error" : "neutral"}
          />
          <Text type="supporting" color="secondary">
            {label}
          </Text>
        </HStack>
      }
    >
      <VStack gap={5}>
        <Text type="supporting" color="secondary">
          This disposable challenge container runs on a teaching VM shared with
          other students. It is not a dedicated virtual machine. Do not enter
          personal credentials, secrets, or sensitive data.
        </Text>
        <VStack gap={2}>
          {status ? (
            <>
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
            </>
          ) : (
            <Text type="body" color="secondary">
              {hasError
                ? "Connection status is temporarily unavailable. This does not consume an admission."
                : "No active challenge environment is available for this assignment."}
            </Text>
          )}
          <HStack gap={3} wrap="wrap">
            <Button
              isLoading={isLoading}
              label="Refresh status"
              onClick={() => void refresh()}
              size="sm"
              variant="secondary"
            />
            <Button
              isLoading={isTicketLoading}
              label={ticket ? "Hide ticket" : "Reveal ticket"}
              onClick={() => void reveal()}
              size="sm"
              variant="secondary"
            />
          </HStack>
        </VStack>

        {ticket && (
          <VStack gap={3}>
            <Heading level={4}>Reusable account ticket</Heading>
            <Text type="code" className="challenge-ticket-value">
              {ticket.ticket}
            </Text>
            <HStack gap={3} wrap="wrap">
              <Button
                label="Copy ticket"
                onClick={() => void copyTicket()}
                size="sm"
              />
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
              Generation {ticket.generation}. The ticket is held only in this
              island's memory; hide it when finished.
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
              First set AINIGMA_TICKET in your shell. The examples intentionally
              keep the secret out of URLs and command text.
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
          Deadline or assignment completion stops the container and its
          connections. Inactivity may close the instance as well.
        </Text>
      </VStack>
    </AssignmentIsland>
  );
}
