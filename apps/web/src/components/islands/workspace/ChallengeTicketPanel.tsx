import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import type { ChallengeTicket } from "../../../lib/assignment-workspace/contract";
import { formatCopy, type WorkspaceCopy } from "../../../lib/assignment-workspace/display";

interface Props {
  ticket: ChallengeTicket;
  rotation: "idle" | "confirming" | "rotating";
  copy: WorkspaceCopy;
  onCopy: () => void;
  onRotate: () => void;
  onCancelRotation: () => void;
}

/** The revealed account ticket. Rotation asks for a second click because it ends live sessions. */
export default function ChallengeTicketPanel({
  ticket,
  rotation,
  copy,
  onCopy,
  onRotate,
  onCancelRotation,
}: Props) {
  const isConfirming = rotation === "confirming";
  return (
    <VStack gap={3}>
      <Heading level={4}>{copy.accountTicket}</Heading>
      <Text type="code" className="challenge-ticket-value">
        {ticket.ticket}
      </Text>
      <HStack gap={3} wrap="wrap">
        <Button label={copy.copyTicket} onClick={onCopy} size="sm" />
        <Button
          isLoading={rotation === "rotating"}
          label={isConfirming ? copy.confirmRotationButton : copy.rotateTicket}
          onClick={onRotate}
          size="sm"
          variant={isConfirming ? "destructive" : "secondary"}
        />
        {isConfirming && (
          <Button
            label={copy.cancelRotation}
            onClick={onCancelRotation}
            size="sm"
            variant="ghost"
          />
        )}
      </HStack>
      <Text type="supporting" color="secondary">
        {formatCopy(copy.ticketGeneration, { generation: ticket.generation })}
      </Text>
    </VStack>
  );
}
