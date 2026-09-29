import { useId, type ReactNode } from "react";
import { Grid } from "@astryxdesign/core/Grid";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { ProgressBar } from "@astryxdesign/core/ProgressBar";
import { CircleCheck } from "lucide-react";
import type {
  AssignmentWorksheetDefinition,
  AssignmentWorksheetQuestion,
} from "../../lib/assignment-workspace/worksheet";
import { getMessages, type Locale } from "../../lib/i18n";

interface Props {
  worksheet: AssignmentWorksheetDefinition;
  locale: Locale;
  completedSubparts?: readonly string[];
  renderAnswer?: (question: AssignmentWorksheetQuestion) => ReactNode;
}

/** One presentation for the public question sheet and the authenticated answer form. */
export default function AssignmentWorksheet({
  worksheet,
  locale,
  completedSubparts,
  renderAnswer,
}: Props) {
  const id = useId();
  const copy = getMessages(locale).assignmentWorkspace.worksheet;
  const accepted = new Set(completedSubparts);
  const questions = worksheet.sections.flatMap((section) => section.questions);
  const completed = questions.filter((question) => accepted.has(question.subpartKey)).length;
  const progressLabel = (count: number, total: number) =>
    copy.progress.replace("{completed}", String(count)).replace("{total}", String(total));
  let questionNumber = 0;

  return (
    <VStack className="assignment-worksheet" gap={0}>
      <VStack className="assignment-worksheet-progress" gap={2}>
        <HStack gap={3} hAlign="between" vAlign="center" wrap="wrap">
          <Text type="supporting" weight="medium">
            {completedSubparts
              ? progressLabel(completed, questions.length)
              : copy.questionCount.replace("{total}", String(questions.length))}
          </Text>
          <Text type="supporting" color="secondary">
            {copy.anyOrder}
          </Text>
        </HStack>
        {completedSubparts && (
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
          accepted.has(question.subpartKey),
        ).length;
        return (
          <VStack
            as="section"
            className="assignment-worksheet-section"
            gap={0}
            key={section.questions[0]!.subpartKey}
            aria-labelledby={`${id}-${sectionIndex}`}
          >
            <VStack as="header" className="assignment-worksheet-section-header" gap={2} padding={4}>
              <HStack gap={3} hAlign="between" vAlign="start">
                <Heading
                  level={4}
                  className="assignment-worksheet-section-title"
                  id={`${id}-${sectionIndex}`}
                >
                  {section.title}
                </Heading>
                {completedSubparts && (
                  <Text
                    type="supporting"
                    className="assignment-worksheet-section-count"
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
              const isComplete = accepted.has(question.subpartKey);
              return (
                <Grid
                  className="assignment-worksheet-question"
                  columns={{ minWidth: 250, max: 2 }}
                  gap={5}
                  align="start"
                  key={question.subpartKey}
                  data-completed={isComplete}
                >
                  <HStack gap={3} vAlign="start">
                    <Text
                      type="code"
                      className="assignment-worksheet-question-number"
                      aria-hidden="true"
                    >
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
