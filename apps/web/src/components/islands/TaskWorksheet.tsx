import { useId, type ReactNode } from "react";
import { Grid } from "@astryxdesign/core/Grid";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { ProgressBar } from "@astryxdesign/core/ProgressBar";
import { CircleCheck } from "lucide-react";
import type {
  TaskWorksheetDefinition,
  TaskWorksheetQuestion,
} from "../../lib/task-workspace/worksheet";
import { getMessages, type Locale } from "../../lib/i18n";

interface Props {
  worksheet: TaskWorksheetDefinition;
  locale: Locale;
  completedStages?: readonly string[];
  renderAnswer?: (question: TaskWorksheetQuestion) => ReactNode;
}

/** One presentation for the public question sheet and the authenticated answer form. */
export default function TaskWorksheet({ worksheet, locale, completedStages, renderAnswer }: Props) {
  const id = useId();
  const copy = getMessages(locale).taskWorkspace.worksheet;
  const accepted = new Set(completedStages);
  const questions = worksheet.sections.flatMap((section) => section.questions);
  const completed = questions.filter((question) => accepted.has(question.stageKey)).length;
  const progressLabel = (count: number, total: number) =>
    copy.progress.replace("{completed}", String(count)).replace("{total}", String(total));
  let questionNumber = 0;

  return (
    <VStack className="task-worksheet" gap={0}>
      <VStack className="task-worksheet-progress" gap={2}>
        <HStack gap={3} hAlign="between" vAlign="center" wrap="wrap">
          <Text type="supporting" weight="medium">
            {completedStages
              ? progressLabel(completed, questions.length)
              : copy.questionCount.replace("{total}", String(questions.length))}
          </Text>
          <Text type="supporting" color="secondary">
            {copy.anyOrder}
          </Text>
        </HStack>
        {completedStages && (
          <ProgressBar
            isLabelHidden
            label={copy.progressLabel}
            value={completed}
            max={questions.length}
            variant={completed === questions.length ? "success" : "accent"}
          />
        )}
      </VStack>
      {worksheet.sections.map((section, sectionIndex) => {
        const sectionCompleted = section.questions.filter((question) =>
          accepted.has(question.stageKey),
        ).length;
        return (
          <VStack
            as="section"
            className="task-worksheet-section"
            gap={0}
            key={section.questions[0]!.stageKey}
            aria-labelledby={`${id}-${sectionIndex}`}
          >
            <VStack as="header" className="task-worksheet-section-header" gap={2} padding={4}>
              <HStack gap={3} hAlign="between" vAlign="start">
                <Heading
                  level={4}
                  className="task-worksheet-section-title"
                  id={`${id}-${sectionIndex}`}
                >
                  {section.title}
                </Heading>
                {completedStages && (
                  <Text
                    type="supporting"
                    className="task-worksheet-section-count"
                    hasTabularNumbers
                    aria-label={progressLabel(sectionCompleted, section.questions.length)}
                  >
                    {sectionCompleted} / {section.questions.length}
                  </Text>
                )}
              </HStack>
              {section.description && (
                <Text type="supporting" color="secondary">
                  {section.description}
                </Text>
              )}
            </VStack>
            {section.questions.map((question) => {
              questionNumber += 1;
              const isComplete = accepted.has(question.stageKey);
              return (
                <Grid
                  className="task-worksheet-question"
                  columns={{ minWidth: 250, max: 2 }}
                  gap={5}
                  align="start"
                  key={question.stageKey}
                  data-completed={isComplete}
                >
                  <HStack gap={3} vAlign="start">
                    <Text type="code" className="task-worksheet-question-number" aria-hidden="true">
                      {isComplete ? (
                        <CircleCheck size={18} />
                      ) : (
                        String(questionNumber).padStart(2, "0")
                      )}
                    </Text>
                    <VStack gap={1}>
                      <Heading level={5}>{question.question}</Heading>
                      {question.description && (
                        <Text type="supporting" color="secondary">
                          {question.description}
                        </Text>
                      )}
                    </VStack>
                  </HStack>
                  {renderAnswer
                    ? renderAnswer(question)
                    : question.hint && (
                        <Text type="supporting" color="secondary">
                          {question.hint}
                        </Text>
                      )}
                </Grid>
              );
            })}
          </VStack>
        );
      })}
    </VStack>
  );
}
