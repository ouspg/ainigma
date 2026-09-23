import type { ReactNode } from "react";
import { Card } from "@astryxdesign/core/Card";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";

interface Props {
  eyebrow: string;
  title: string;
  description: string;
  status: ReactNode;
  children: ReactNode;
}

/**
 * Shared shell for authenticated assignment interactions.
 *
 * Runtime results such as generated artifacts, learner-specific files, and instance
 * connection metadata belong in this island's stateful children. The static
 * assignment-file panel is intentionally build-time only and never receives
 * learner data.
 */
export default function AssignmentIsland({ eyebrow, title, description, status, children }: Props) {
  return (
    <Card className="assignment-island" padding={5}>
      <VStack gap={4}>
        <HStack gap={3} vAlign="start">
          <StackItem size="fill">
            <VStack gap={1}>
              <Text type="supporting" color="secondary" weight="medium">
                {eyebrow}
              </Text>
              <Heading level={3}>{title}</Heading>
              <Text type="body" color="secondary">
                {description}
              </Text>
            </VStack>
          </StackItem>
          {status}
        </HStack>
        {children}
      </VStack>
    </Card>
  );
}
