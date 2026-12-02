import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vite-plus/test";
import TaskWorksheet from "./TaskWorksheet";
import TaskAnswerForm from "./TaskAnswerForm";
import { getMessages } from "../../lib/i18n";
import { parseCourseRouteKey } from "../../lib/learning/identifiers";
import type { TaskWorksheetDefinition } from "../../lib/task-workspace/worksheet";

const worksheet = {
  title: "Investigation",
  description: "Follow the evidence.",
  sections: [
    {
      title: "PDF analysis",
      description: "Trace the document's opening action.",
      questions: [
        {
          stageKey: "file",
          question: "Which file is suspicious?",
          hint: "Use the full filename.",
        },
        { stageKey: "target", question: "What is the target?" },
      ],
    },
  ],
} satisfies TaskWorksheetDefinition;

describe("assignment worksheet rendering", () => {
  it("separates the section heading and introduction from the question rows", () => {
    const html = renderToStaticMarkup(<TaskWorksheet worksheet={worksheet} locale="en" />);
    const header = html.match(/<header\b[\s\S]*?<\/header>/)?.[0];
    expect(header).toBeDefined();
    expect(header).toMatch(/<h4\b[^>]*>PDF analysis<\/h4>/);
    expect(header).toContain("Trace the document&#x27;s opening action.");
    expect(header).not.toContain("Which file is suspicious?");
  });

  it("keeps public questions readable without exposing answer controls or progress", () => {
    const html = renderToStaticMarkup(<TaskWorksheet worksheet={worksheet} locale="en" />);
    expect(html).toContain("Which file is suspicious?");
    expect(html).toContain("Use the full filename.");
    expect(html).toContain("2 questions");
    expect(html).not.toContain("<input");
    expect(html).not.toContain('role="progressbar"');
  });

  it("keeps accepted questions visible alongside unfinished answer fields", () => {
    const completedStages = ["file"];
    const html = renderToStaticMarkup(
      <TaskWorksheet
        worksheet={worksheet}
        locale="en"
        completedStages={completedStages}
        renderAnswer={(question) => (
          <TaskAnswerForm
            taskKey="document-analysis"
            courseRouteKey={parseCourseRouteKey("test-course-a-local")}
            availability={{ state: "ready", generationId: "70000000-0000-4000-8000-000000000002" }}
            stageKey={question.stageKey}
            label={question.question}
            buttonLabel="Check"
            completed={completedStages.includes(question.stageKey)}
            question={question}
            copy={getMessages("en").taskWorkspace.answer}
            onSubmitted={() => {}}
          />
        )}
      />,
    );
    expect(html).toContain("Which file is suspicious?");
    expect(html).toContain("Accepted");
    expect(html).toContain("1 / 2 accepted");
    expect(html.match(/<input\b/g)).toHaveLength(1);
    expect(html).toContain("What is the target?");
  });
});
