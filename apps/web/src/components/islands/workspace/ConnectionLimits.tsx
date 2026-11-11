import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import type { ChallengeConnectionStatus } from "../../../lib/assignment-workspace/contract";
import {
  connectionOutcomeLabel,
  formatBytes,
  formatCopy,
  formatRefillRate,
  formatTimestamp,
  type WorkspaceCopy,
} from "../../../lib/assignment-workspace/display";
import type { Locale } from "../../../lib/i18n";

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

interface Props {
  status: ChallengeConnectionStatus;
  isConnectionReady: boolean;
  copy: WorkspaceCopy;
  locale: Locale;
}

/** The lab's destination and the admission limits the challenge ingress enforces. */
export default function ConnectionLimits({ status, isConnectionReady, copy, locale }: Props) {
  return (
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
  );
}
