import { useState } from "react";
import { EmptyState } from "@astryxdesign/core/EmptyState";
import { List, ListItem } from "@astryxdesign/core/List";
import { SegmentedControl, SegmentedControlItem } from "@astryxdesign/core/SegmentedControl";
import { HStack, StackItem, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { Check, ChevronRight, FlaskConical } from "lucide-react";
import { getMessages, type Locale } from "../../lib/i18n";
import type { DashboardTask } from "../../lib/learning/types";
import { formatTaskDeadline } from "../../lib/progress/format-task-deadline";
import { localizedPath } from "../../lib/routes";

interface Props {
  tasks: DashboardTask[];
  locale: Locale;
}

type TaskFilter = "todo" | "completed" | "all";

function filterTasks(tasks: DashboardTask[], filter: TaskFilter): DashboardTask[] {
  if (filter === "completed") return tasks.filter((item) => item.status === "completed");
  if (filter === "todo") return tasks.filter((item) => item.status !== "completed");
  return tasks;
}

export default function DashboardTasks({ tasks, locale }: Props) {
  const [filter, setFilter] = useState<TaskFilter>("all");
  const copy = getMessages(locale).dashboard;
  const visibleTasks = filterTasks(tasks, filter);
  const emptyState =
    tasks.length === 0 || filter === "all"
      ? { title: copy.emptyAllTitle, description: copy.emptyAllDescription }
      : filter === "completed"
        ? { title: copy.emptyCompletedTitle, description: copy.emptyCompletedDescription }
        : { title: copy.emptyUpcomingTitle, description: copy.emptyUpcomingDescription };

  return (
    <VStack as="section" id="assignments" aria-labelledby="tasks-heading" gap={3}>
      <HStack className="section-heading-row" gap={4} vAlign="center" wrap="wrap">
        <StackItem size="fill">
          <VStack gap={1}>
            <Heading id="tasks-heading" level={2}>
              {copy.tasks}
            </Heading>
            <Text type="supporting" color="secondary">
              {copy.taskSummary}
            </Text>
          </VStack>
        </StackItem>
        <SegmentedControl
          label={copy.filterTasks}
          onChange={(value) => setFilter(value as TaskFilter)}
          size="sm"
          value={filter}
        >
          <SegmentedControlItem label={copy.all} value="all" />
          <SegmentedControlItem label={copy.todo} value="todo" />
          <SegmentedControlItem label={copy.completed} value="completed" />
        </SegmentedControl>
      </HStack>

      {visibleTasks.length > 0 ? (
        <List
          className="task-list"
          density="balanced"
          hasDividers
          header={<Text className="visually-hidden">{copy.availableTasks}</Text>}
        >
          {visibleTasks.map((item) => {
            const isCompleted = item.status === "completed";
            return (
              <ListItem
                description={
                  <Text type="supporting" color="secondary">
                    {item.supporting}
                  </Text>
                }
                endContent={
                  <HStack className="task-end" gap={3} vAlign="center">
                    <VStack gap={0.5} hAlign="end">
                      <Text type="supporting" weight="medium">
                        {item.effectiveDeadline ? (
                          <>
                            {copy.deadline}:{" "}
                            <time dateTime={item.effectiveDeadline}>
                              {formatTaskDeadline(item.effectiveDeadline, locale)}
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
                    className={`task-icon${isCompleted ? " is-completed" : ""}`}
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
