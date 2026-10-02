import { describe, expect, it } from "vite-plus/test";
import {
  buildCourseDefinitions,
  buildCourseFileManifest,
  type AuthoredCourseRecord,
} from "../../../scripts/build-course-manifest";
import { courseEntrySchema } from "./course-frontmatter";

function record(sourcePath: string, data: unknown): AuthoredCourseRecord {
  return { sourcePath, data: courseEntrySchema.parse(data) };
}

function course(slug: string, courseDefinitionKey = slug, catalogOrder = 0) {
  return record(`${slug}/index.mdx`, {
    kind: "course",
    courseDefinitionKey,
    catalogOrder,
    code: "TEST1000",
    navMark: "TST",
    tone: "blue",
    title: `Course ${slug}`,
    summary: "Course summary",
  });
}

function week(courseSlug: string, weekSlug: string, weekNumber: number) {
  return record(`${courseSlug}/${weekSlug}/index.mdx`, {
    kind: "week",
    weekNumber,
    title: `Week ${weekNumber}`,
    summary: "Week summary",
  });
}

function assignment(courseSlug: string, weekSlug: string, slug: string, order = 0) {
  return record(`${courseSlug}/${weekSlug}/${slug}.mdx`, {
    kind: "assignment",
    order,
    title: `Assignment ${slug}`,
    summary: "Assignment summary",
    estimatedMinutes: 30,
    points: 10,
  });
}

function assignmentWithFiles(
  courseSlug: string,
  weekSlug: string,
  slug: string,
  files: readonly Record<string, unknown>[],
) {
  return record(`${courseSlug}/${weekSlug}/${slug}.mdx`, {
    kind: "assignment",
    order: 0,
    title: `Assignment ${slug}`,
    summary: "Assignment summary",
    estimatedMinutes: 30,
    points: 10,
    files,
  });
}

function reading(
  courseSlug: string,
  weekSlug: string,
  slug: string,
  order = 0,
  files: readonly Record<string, unknown>[] = [],
) {
  return record(`${courseSlug}/${weekSlug}/readings/${slug}.mdx`, {
    kind: "reading",
    order,
    title: `Reading ${slug}`,
    summary: "Reading summary",
    estimatedMinutes: 20,
    files,
  });
}

describe("course manifest", () => {
  it("keeps the authored identity independent from the directory and route slug", () => {
    const definitions = buildCourseDefinitions([
      course("renamed-course-directory", "stable-course-definition"),
    ]);

    expect(definitions[0]?.courseDefinitionSlug).toBe("renamed-course-directory");
    expect(definitions[0]?.courseDefinitionKey).toBe("stable-course-definition");
  });

  it("is deterministic when filesystem input order changes", () => {
    const records = [
      course("course-b", "definition-b", 2),
      assignment("course-a", "week-01", "zeta", 1),
      reading("course-a", "week-01", "last", 2),
      week("course-a", "week-02", 2),
      course("course-a", "definition-a", 1),
      assignment("course-a", "week-01", "alpha", 1),
      reading("course-a", "week-01", "first", 1),
      week("course-a", "week-01", 1),
    ];

    const definitions = buildCourseDefinitions(records);
    expect(buildCourseDefinitions([...records].reverse())).toEqual(definitions);
    expect(definitions.map((definition) => definition.courseDefinitionKey)).toEqual([
      "definition-a",
      "definition-b",
    ]);
    expect(definitions[0]?.weeks.map((entry) => entry.slug)).toEqual(["week-01", "week-02"]);
    expect(definitions[0]?.weeks[0]?.assignments.map((entry) => entry.slug)).toEqual([
      "alpha",
      "zeta",
    ]);
    expect(definitions[0]?.weeks[0]?.readings.map((entry) => entry.slug)).toEqual([
      "first",
      "last",
    ]);
  });

  it("orders week pages alongside assignments by their authored order", () => {
    const definition = buildCourseDefinitions([
      course("course-a"),
      week("course-a", "week-01", 1),
      assignment("course-a", "week-01", "task-one", 1),
      record("course-a/week-01/grading.md", {
        kind: "course-page",
        page: "grading",
        order: 0,
        title: "Grading",
        summary: "Grading details",
      }),
    ])[0];

    expect(definition?.weeks[0]?.navigation).toEqual([
      { kind: "page", slug: "grading", title: "Grading" },
      { kind: "assignment", slug: "task-one", title: "Assignment task-one" },
    ]);
  });

  it("excludes hidden course pages from generated definitions", () => {
    const definition = buildCourseDefinitions([
      course("course-a"),
      week("course-a", "week-01", 1),
      assignment("course-a", "week-01", "task-one", 1),
      record("course-a/week-01/grading.md", {
        kind: "course-page",
        page: "grading",
        hidden: true,
        order: 0,
        title: "Grading",
        summary: "Grading details",
      }),
      record("course-a/materials.md", {
        kind: "course-page",
        page: "materials",
        hidden: true,
        order: 0,
        title: "Materials",
        summary: "Course materials",
      }),
    ])[0];

    expect(definition?.pages).toEqual([]);
    expect(definition?.weeks[0]?.pages).toEqual([]);
    expect(definition?.weeks[0]?.navigation).toEqual([
      { kind: "assignment", slug: "task-one", title: "Assignment task-one" },
    ]);
    expect(definition?.assignmentCount).toBe(1);
  });

  it("builds highlighted text previews while keeping binary files as downloads", async () => {
    const records = [
      assignmentWithFiles("software-hardware-security", "week-03", "task-1-buffer-overflows", [
        {
          id: "source",
          path: "assets/src/vuln_progs/overflow.c",
          language: "C",
          preview: true,
        },
        {
          id: "binary",
          path: "assets/prog_bins/task1",
        },
      ]),
    ];

    const files = (await buildCourseFileManifest(records))[
      "software-hardware-security/week-03/task-1-buffer-overflows"
    ];
    expect(files?.[0]?.preview?.html).toContain("stackoverflow");
    expect(files?.[0]?.preview?.html).toContain('class="shiki');
    expect(files?.[0]?.preview?.html).toContain('data-line-numbers="on"');
    expect(files?.[0]?.preview?.html).toContain("--shiki-academic-light");
    expect(files?.[0]?.preview?.html).toContain("&#x3C;");
    expect(files?.[0]?.preview?.html).not.toContain("<script");
    expect(files?.[0]?.language).toBe("C");
    expect(files?.[0]?.preview?.url).toBe(
      "/course-file-previews/software-hardware-security/week-03/src/vuln_progs/overflow.c",
    );
    expect(files?.[0]?.url).toBe(
      "/course-assets/software-hardware-security/week-03/src/vuln_progs/overflow.c",
    );
    expect(files?.[1]?.url).toBe(
      "/course-assets/software-hardware-security/week-03/prog_bins/task1",
    );
    expect(files?.[1]?.language).toBe("Binary");
    expect(files?.[1]?.preview?.html).toBeUndefined();
  });

  it("attaches files declared by a reading", async () => {
    const files = (
      await buildCourseFileManifest([
        reading("software-hardware-security", "week-03", "remote-targets", 0, [
          {
            id: "target-dockerfile",
            path: "assets/docker/Dockerfile",
            language: "Dockerfile",
          },
        ]),
      ])
    )["software-hardware-security/week-03/readings/remote-targets"];

    expect(files?.[0]?.url).toBe(
      "/course-assets/software-hardware-security/week-03/docker/Dockerfile",
    );
    expect(files?.[0]?.language).toBe("Dockerfile");
  });

  it("shares a preview without enabling it for a download-only reference", async () => {
    const file = { id: "source", path: "assets/src/vuln_progs/overflow.c", language: "C" };
    const records = [
      assignmentWithFiles("software-hardware-security", "week-03", "first", [
        { ...file, preview: true },
      ]),
      assignmentWithFiles("software-hardware-security", "week-03", "second", [
        { ...file, preview: true },
      ]),
      reading("software-hardware-security", "week-03", "download", 0, [file]),
    ];
    const files = await buildCourseFileManifest(records);
    const first = files["software-hardware-security/week-03/first"]?.[0];
    const second = files["software-hardware-security/week-03/second"]?.[0];
    const download = files["software-hardware-security/week-03/readings/download"]?.[0];

    expect(first?.preview?.html).toContain("stackoverflow");
    expect(second?.preview).toEqual(first?.preview);
    expect(download?.url).toBe(first?.url);
    expect(download?.preview).toBeUndefined();
    expect(await buildCourseFileManifest([...records].reverse())).toEqual(files);
  });

  it("rejects conflicting languages for one shared preview", async () => {
    const file = { id: "source", path: "assets/src/vuln_progs/overflow.c", preview: true };
    await expect(
      buildCourseFileManifest([
        assignmentWithFiles("software-hardware-security", "week-03", "first", [
          { ...file, language: "C" },
        ]),
        assignmentWithFiles("software-hardware-security", "week-03", "second", [
          { ...file, language: "Python" },
        ]),
      ]),
    ).rejects.toThrow("conflicting preview languages");
  });

  it.each([
    {
      name: "duplicate file IDs",
      files: [
        {
          id: "same",
          path: "assets/src/vuln_progs/overflow.c",
        },
        {
          id: "same",
          path: "assets/src/vuln_progs/overflow.c",
        },
      ],
      message: "Duplicate assignment file ID same",
    },
    {
      name: "a file listed twice under different IDs",
      files: [
        { id: "first", path: "assets/src/vuln_progs/overflow.c" },
        { id: "second", path: "assets/src/vuln_progs/overflow.c" },
      ],
      message: "is listed more than once",
    },
    {
      name: "files outside the week's authored asset root",
      files: [{ id: "private", path: "private/student.txt" }],
      message: "must be under that week's assets/ directory",
    },
    {
      name: "binary previews",
      files: [
        {
          id: "binary",
          path: "assets/prog_bins/task1",
          language: "text",
          preview: true,
        },
      ],
      message: "is binary; set preview: false",
    },
    {
      name: "previews without a language",
      files: [
        {
          id: "source",
          path: "assets/src/vuln_progs/overflow.c",
          preview: true,
        },
      ],
      message: "must declare a language",
    },
  ])("rejects $name", async ({ files, message }) => {
    await expect(
      buildCourseFileManifest([
        assignmentWithFiles("software-hardware-security", "week-03", "files", files),
      ]),
    ).rejects.toThrow(message);
  });

  it.each([
    {
      name: "an assignment without a week overview",
      records: [course("course-a"), assignment("course-a", "week-01", "orphan")],
      message: "has no containing week",
    },
    {
      name: "a reused durable course key",
      records: [course("course-a", "shared-key"), course("course-b", "shared-key")],
      message: "Duplicate course definition key shared-key",
    },
    {
      name: "a duplicate week number",
      records: [
        course("course-a"),
        week("course-a", "week-01", 1),
        week("course-a", "intro-week", 1),
      ],
      message: "Duplicate week number 1",
    },
    {
      name: "a course page whose filename disagrees with its page type",
      records: [
        course("course-a"),
        record("course-a/materials.mdx", {
          kind: "course-page",
          page: "announcements",
          order: 0,
          title: "Announcements",
          summary: "Course announcements",
        }),
      ],
      message: "disagrees with page field announcements",
    },
    {
      name: "a reading outside its readings folder",
      records: [
        course("course-a"),
        week("course-a", "week-01", 1),
        record("course-a/week-01/reference.mdx", {
          kind: "reading",
          order: 0,
          title: "Reference",
          summary: "Reference material",
          estimatedMinutes: 10,
        }),
      ],
      message: "expected course-a/<week>/readings/<reading>.mdx",
    },
    {
      name: "an assignment inside the readings folder",
      records: [
        course("course-a"),
        week("course-a", "week-01", 1),
        record("course-a/week-01/readings/not-a-reading.mdx", {
          kind: "assignment",
          order: 0,
          title: "Assignment",
          summary: "Assignment summary",
          estimatedMinutes: 10,
          points: 1,
        }),
      ],
      message: "expected course-a/<week>/<assignment>.mdx",
    },
  ])("rejects $name", ({ records, message }) => {
    expect(() => buildCourseDefinitions(records)).toThrow(message);
  });
});
