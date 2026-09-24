import { useState } from "react";
import { EmptyState } from "@astryxdesign/core/EmptyState";
import { List, ListItem } from "@astryxdesign/core/List";
import { SegmentedControl, SegmentedControlItem } from "@astryxdesign/core/SegmentedControl";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { Check, ChevronRight, FlaskConical } from "lucide-react";
import { getMessages, type Locale } from "../../lib/i18n";
import type { DashboardAssignment } from "../../lib/learning/types";
import { formatAssignmentDeadline } from "../../lib/progress/format-assignment-deadline";
import { localizedPath } from "../../lib/routes";

interface Props {
  assignments: DashboardAssignment[];
  locale: Locale;
}

type AssignmentFilter = "todo" | "completed" | "all";

function filterAssignments(
  assignments: DashboardAssignment[],
  filter: AssignmentFilter,
): DashboardAssignment[] {
  if (filter === "completed") return assignments.filter((item) => item.status === "completed");
  if (filter === "todo") return assignments.filter((item) => item.status !== "completed");
  return assignments;
}

export default function DashboardAssignments({ assignments, locale }: Props) {
  const [filter, setFilter] = useState<AssignmentFilter>("all");
  const copy = getMessages(locale).dashboard;
  const visibleAssignments = filterAssignments(assignments, filter);
  const emptyState =
    assignments.length === 0 || filter === "all"
      ? { title: copy.emptyAllTitle, description: copy.emptyAllDescription }
      : filter === "completed"
        ? { title: copy.emptyCompletedTitle, description: copy.emptyCompletedDescription }
        : { title: copy.emptyUpcomingTitle, description: copy.emptyUpcomingDescription };

  return (
    <VStack as="section" id="assignments" aria-labelledby="assignments-heading" gap={3}>
      <HStack className="section-heading-row" gap={4} vAlign="center" wrap="wrap">
        <StackItem size="fill">
          <VStack gap={1}>
            <Heading id="assignments-heading" level={2}>
              {copy.assignments}
            </Heading>
            <Text type="supporting" color="secondary">
              {copy.assignmentSummary}
            </Text>
          </VStack>
        </StackItem>
        <SegmentedControl
          label={copy.filterAssignments}
          onChange={(value) => setFilter(value as AssignmentFilter)}
          size="sm"
          value={filter}
        >
          <SegmentedControlItem label={copy.all} value="all" />
          <SegmentedControlItem label={copy.todo} value="todo" />
          <SegmentedControlItem label={copy.completed} value="completed" />
        </SegmentedControl>
      </HStack>

      {visibleAssignments.length > 0 ? (
        <List
          className="assignment-list"
          density="balanced"
          hasDividers
          header={<Text className="visually-hidden">{copy.availableAssignments}</Text>}
        >
          {visibleAssignments.map((item) => {
            const isCompleted = item.status === "completed";
            return (
              <ListItem
                description={
                  <Text type="supporting" color="secondary">
                    {item.supporting}
                  </Text>
                }
                endContent={
                  <HStack className="assignment-end" gap={3} vAlign="center">
                    <VStack gap={0.5} hAlign="end">
                      <Text type="supporting" weight="medium">
                        {item.effectiveDeadline ? (
                          <>
                            {copy.deadline}:{" "}
                            <time dateTime={item.effectiveDeadline}>
                              {formatAssignmentDeadline(item.effectiveDeadline, locale)}
                            </time>
                          </>
                        ) : (
                          copy.deadlineUnset
                        )}
                      </Text>
                      <Text type="supporting" color="secondary">
                        {copy.status[item.status]}
                      </Text>
                    </VStack>
                    <ChevronRight size={17} aria-hidden="true" />
                  </HStack>
                }
                href={localizedPath(locale, item.href)}
                key={item.id}
                label={
                  <Text
                    type="body"
                    weight="medium"
                    hasStrikethrough={isCompleted}
                    color={isCompleted ? "secondary" : "primary"}
                  >
                    {item.title}
                  </Text>
                }
                startContent={
                  <span
                    className={`assignment-icon${isCompleted ? " is-completed" : ""}`}
                    aria-hidden="true"
                  >
                    {isCompleted ? <Check size={17} /> : <FlaskConical size={17} />}
                  </span>
                }
              />
            );
          })}
        </List>
      ) : (
        <EmptyState description={emptyState.description} isCompact title={emptyState.title} />
      )}
    </VStack>
  );
}
