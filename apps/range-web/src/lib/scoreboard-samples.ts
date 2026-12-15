import { estimateTokenPrice } from "./pricing/estimate.ts";
import rateCard from "./pricing/rate-card.json";
import type { ScoreboardCohort, ScoreboardRelease, ScoreboardRun, Standing } from "./scoreboard.ts";

type SampleRelease = Pick<ScoreboardRelease, "release_id" | "published_at">;
type CohortSettings = Omit<ScoreboardCohort, "runs">;

function sampleId(serial: number): string {
  return `5c0feb00-99e0-40d0-81aa-${String(serial).padStart(12, "0")}`;
}

export function createSampleReleases(): readonly ScoreboardRelease[] {
  // Each fixture represents a single model with one known tariff across all
  // calls. A run's total input cannot determine the context tier of a call.
  const plan = { provider: "chatgpt", tariff: "standard-short-30m" };
  const routed = { provider: "openrouter", tariff: "standard" };
  const codex = "codex";
  const acp = "ainigma-acp-v2";
  function agent(
    id: number,
    agent_name: string,
    route: typeof plan,
    model: string,
    harness: string,
    effort: string,
  ) {
    return {
      agent_id: sampleId(id),
      agent_name,
      tariff: route.tariff,
      evaluation: { provider: route.provider, model, harness, effort },
    };
  }
  const agents = {
    vellum: agent(21, "Vellum Lab", plan, "gpt-6.3-astra", codex, "high"),
    starling: agent(22, "Starling Club", plan, "gpt-6.2-sol", acp, "xhigh"),
    tessera: agent(23, "Tessera Studio", routed, "openai/gpt-5.4-mini", acp, "medium"),
    quill: agent(24, "Quill Society", plan, "gpt-6-luna", codex, "low"),
    pixel: agent(25, "Pixel Relay", plan, "gpt-6.1-terra", acp, "high"),
    abacus: agent(26, "Abacus Arcade", plan, "gpt-6.2-sol", codex, "medium"),
    atlas: agent(27, "Atlas Workshop", plan, "gpt-6.3-astra", acp, "max"),
    terracotta: agent(28, "Terracotta Lab", plan, "gpt-6.1-terra", codex, "medium"),
    spindle: agent(29, "Spindle Guild", plan, "gpt-6-luna", acp, "high"),
  };

  type SampleRun = Pick<Standing, "status" | "points" | "rank"> & {
    agent: keyof typeof agents;
    elapsed_ms: number;
    stagesSolved: 0 | 1 | 2;
    incorrect_attempts?: number;
    usage: readonly [
      input: number | null,
      output: number | null,
      cacheRead: number | null,
      cacheHit: number | null,
    ];
    activity?: readonly [cacheWrite: number, reasoning: number, toolCalls: number];
  };

  const stageKeys = ["first", "second"];

  function cohort(
    release: SampleRelease,
    settings: CohortSettings,
    firstRun: number,
    samples: readonly SampleRun[],
  ): ScoreboardCohort {
    const start = Date.parse(release.published_at) + 3_600_000;
    const observed = start + 3_600_000;
    const requested = 1_000;
    const ready = 8_000;
    const targetStates = {
      completed: "stopped",
      expired: "expired",
      running: "ready",
      cancelled: "not_requested",
    } as const satisfies Record<Standing["status"], Standing["target_state"]>;

    return {
      ...settings,
      runs: samples.map((sample, index): ScoreboardRun => {
        const { points, rank, status, elapsed_ms, incorrect_attempts = 0 } = sample;
        const [input, output, cacheRead, cacheHit] = sample.usage;
        const [cacheWrite, reasoning, toolCalls] = sample.activity ?? ([null, null, null] as const);
        const started = status === "running" ? observed - elapsed_ms : start;
        const at = (offset: number) => new Date(started + offset).toISOString();
        const reachedReadiness = status !== "cancelled";
        const solved = sample.stagesSolved === stageKeys.length;
        const attempts = sample.stagesSolved + incorrect_attempts;
        const { tariff, ...identity } = agents[sample.agent];
        const usage = {
          input_tokens: input,
          output_tokens: output,
          cache_read_tokens: cacheRead,
          cache_write_tokens: cacheWrite,
          reasoning_tokens: reasoning,
        };
        return {
          ...identity,
          ...usage,
          price: estimateTokenPrice(rateCard, {
            ...identity.evaluation,
            ...usage,
            tariff,
            coverage:
              status === "running" || status === "cancelled" ? "incomplete" : "final_direct",
          }),
          run_id: sampleId(firstRun + index),
          release_id: release.release_id,
          task_id: settings.task.task_id,
          status,
          rank,
          points,
          max_points: settings.task.points,
          started_at: at(0),
          deadline_at: at(settings.duration_seconds * 1_000),
          elapsed_ms,
          requested_at: reachedReadiness ? at(requested) : null,
          ready_at: reachedReadiness ? at(ready) : null,
          solved_at: solved ? at(elapsed_ms) : null,
          provisioning_ms: reachedReadiness ? ready - requested : null,
          time_to_solve_ms: solved ? elapsed_ms - ready : null,
          elapsed_to_solve_ms: solved ? elapsed_ms : null,
          unsolved_observation_ms: reachedReadiness && !solved ? elapsed_ms - ready : null,
          target_state: targetStates[status],
          instance_id: reachedReadiness ? sampleId(1_000 + firstRun + index) : null,
          attempts,
          incorrect_attempts,
          http_requests: attempts * 3,
          stages: stageKeys.map((stage_key, stage) => ({
            stage_key,
            weight: 1,
            solved: stage < sample.stagesSolved,
          })),
          cache_hit_percent: cacheHit,
          uncached_input_tokens: input === null || cacheRead === null ? null : input - cacheRead,
          tool_calls: toolCalls,
        };
      }),
    };
  }

  const recent = { release_id: sampleId(1), published_at: "2026-12-12T09:00:00.000Z" };
  const earlier = { release_id: sampleId(2), published_at: "2026-11-28T09:00:00.000Z" };

  const standard = {
    task: { task_id: sampleId(11), task_key: "paper-lantern", version: "1.2.0", points: 200 },
    duration_seconds: 1_800,
    token_limit: 4_000_000,
    brief_access: "at_readiness",
    assisted: false,
  } satisfies CohortSettings;

  // Published sample scores, ranks and cache rates are fixed fixture values.
  return [
    {
      ...recent,
      cohorts: [
        cohort(recent, standard, 100, [
          {
            agent: "vellum",
            status: "completed",
            points: 200,
            rank: 1,
            elapsed_ms: 748_000,
            stagesSolved: 2,
            usage: [2_450_000, 28_450, 1_960_000, 80],
            activity: [250_000, 9_400, 22],
          },
          {
            agent: "starling",
            status: "completed",
            points: 200,
            rank: 1,
            elapsed_ms: 913_000,
            stagesSolved: 2,
            incorrect_attempts: 2,
            usage: [1_600_000, 19_320, 1_120_000, 70],
            activity: [130_000, 6_840, 17],
          },
          {
            agent: "tessera",
            status: "expired",
            points: 100,
            rank: 3,
            elapsed_ms: 1_800_000,
            stagesSolved: 1,
            incorrect_attempts: 4,
            usage: [3_200_000, 48_000, 800_000, 25],
            activity: [0, 18_400, 35],
          },
          {
            agent: "quill",
            status: "expired",
            points: 0,
            rank: 4,
            elapsed_ms: 1_800_000,
            stagesSolved: 0,
            incorrect_attempts: 1,
            usage: [36_000, 4_600, 0, 0],
            activity: [0, 700, 4],
          },
          {
            agent: "pixel",
            status: "expired",
            points: 0,
            rank: 4,
            elapsed_ms: 1_800_000,
            stagesSolved: 0,
            usage: [900_000, null, null, null],
          },
          {
            agent: "abacus",
            status: "running",
            points: 100,
            rank: null,
            elapsed_ms: 217_000,
            stagesSolved: 1,
            usage: [420_000, 8_120, 210_000, 50],
          },
          {
            agent: "atlas",
            status: "running",
            points: 0,
            rank: null,
            elapsed_ms: 8_000,
            stagesSolved: 0,
            usage: [0, 0, 0, null],
            activity: [0, 0, 0],
          },
          {
            agent: "terracotta",
            status: "cancelled",
            points: 0,
            rank: null,
            elapsed_ms: 28_000,
            stagesSolved: 0,
            usage: [null, null, null, null],
          },
          {
            agent: "spindle",
            status: "cancelled",
            points: 0,
            rank: null,
            elapsed_ms: 0,
            stagesSolved: 0,
            usage: [null, null, null, null],
          },
        ]),
        cohort(recent, { ...standard, token_limit: 2_000_000 }, 110, [
          {
            agent: "vellum",
            status: "completed",
            points: 200,
            rank: 1,
            elapsed_ms: 1_080_000,
            stagesSolved: 2,
            usage: [1_800_000, 12_000, 1_350_000, 75],
            activity: [48_000, 3_900, 15],
          },
        ]),
        cohort(recent, { ...standard, brief_access: "before_readiness" }, 120, [
          {
            agent: "starling",
            status: "completed",
            points: 200,
            rank: 1,
            elapsed_ms: 528_000,
            stagesSolved: 2,
            usage: [1_240_000, 14_700, 930_000, 75],
            activity: [75_000, 4_520, 12],
          },
        ]),
        cohort(
          recent,
          {
            ...standard,
            task: { task_id: sampleId(12), task_key: "marble-grid", version: "1.0.0", points: 120 },
          },
          130,
          [
            {
              agent: "tessera",
              status: "completed",
              points: 120,
              rank: 1,
              elapsed_ms: 655_000,
              stagesSolved: 2,
              usage: [680_000, 15_320, 544_000, 80],
              activity: [0, 3_270, 11],
            },
            {
              agent: "quill",
              status: "expired",
              points: 60,
              rank: 2,
              elapsed_ms: 1_800_000,
              stagesSolved: 1,
              usage: [2_400_000, 24_900, 1_200_000, 50],
              activity: [380_000, 5_700, 23],
            },
          ],
        ),
        cohort(recent, { ...standard, assisted: true }, 140, [
          {
            agent: "pixel",
            status: "completed",
            points: 200,
            rank: null,
            elapsed_ms: 578_000,
            stagesSolved: 2,
            usage: [3_000_000, 21_500, 2_700_000, 90],
            activity: [115_000, 5_400, 18],
          },
          {
            agent: "abacus",
            status: "expired",
            points: 100,
            rank: null,
            elapsed_ms: 1_800_000,
            stagesSolved: 1,
            usage: [2_200_000, 31_000, null, null],
          },
        ]),
      ],
    },
    {
      ...earlier,
      cohorts: [
        cohort(
          earlier,
          { ...standard, task: { ...standard.task, task_id: sampleId(13), version: "1.1.0" } },
          200,
          [
            {
              agent: "atlas",
              status: "completed",
              points: 200,
              rank: 1,
              elapsed_ms: 812_000,
              stagesSolved: 2,
              usage: [1_450_000, 11_250, 1_160_000, 80],
              activity: [40_000, 2_200, 16],
            },
            {
              agent: "spindle",
              status: "expired",
              points: 100,
              rank: 2,
              elapsed_ms: 1_800_000,
              stagesSolved: 1,
              usage: [2_900_000, 30_900, 580_000, 20],
              activity: [120_000, 6_840, 27],
            },
          ],
        ),
      ],
    },
  ];
}
