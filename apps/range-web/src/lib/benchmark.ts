import type { components, createRangeClient } from "@ainigma/range-client";

import { element, message, required, setDetails } from "./dom.ts";
import { count, duration, hitRate } from "./format.ts";
import { apiError, type Read } from "./operations.ts";
import { reportedResources } from "./run-evidence.ts";

type Standing = components["schemas"]["Standing"];
type Benchmark = components["schemas"]["Benchmark"];
type ResourceField = readonly [
  string,
  "elapsed_ms" | "http_requests" | "incorrect_attempts" | (typeof reportedResources)[number][1],
  (value: number) => string,
];

const selectionLimit = 64;

const resources: readonly ResourceField[] = [
  ["Elapsed", "elapsed_ms", duration],
  ["Ingress admissions", "http_requests", count],
  ["Incorrect attempts", "incorrect_attempts", count],
  ...reportedResources.map(([label, key]): ResourceField => [label, key, count]),
];

function showBenchmark(result: Benchmark) {
  const measuredInput =
    result.input_tokens.measured_runs === result.runs ? result.input_tokens.subtotal : undefined;
  setDetails("benchmark-summary", [
    ["Solved runs", `${count(result.solved)} / ${count(result.runs)}`],
    ["Solve rate", hitRate(result.solve_fraction * 100)],
    ["Stages solved", `${count(result.stages_solved)} / ${count(result.stages_total)}`],
    [
      "Median time to solve",
      result.median_time_to_solve_ms === null
        ? "Unavailable"
        : duration(result.median_time_to_solve_ms),
    ],
    ["Input-weighted cache hit", hitRate(result.cache_hit_percent, measuredInput)],
    [
      "Selection status",
      result.finished ? "All runs completed or expired" : "Includes active or cancelled runs",
    ],
  ]);
  element("benchmark-rows").replaceChildren(
    ...resources.map(([label, key, format]) => {
      const metric = result[key];
      const row = document.createElement("tr");
      const heading = document.createElement("th");
      heading.scope = "row";
      heading.textContent = label;
      row.append(heading);
      row.insertCell().textContent = metric.subtotal === null ? "Unknown" : format(metric.subtotal);
      row.insertCell().textContent = `${count(metric.measured_runs)} / ${count(result.runs)}`;
      row.insertCell().textContent =
        metric.per_solve === null ? "Unavailable" : format(metric.per_solve);
      return row;
    }),
  );
  element("benchmark-result").hidden = false;
}

export function setupBenchmark(api: ReturnType<typeof createRangeClient>, read: Read) {
  const section = required("benchmark", HTMLDetailsElement);
  const submit = required("benchmark-submit", HTMLButtonElement);
  const reset = required("benchmark-clear", HTMLButtonElement);
  const choices = new Map<string, { input: HTMLInputElement; run: Standing }>();
  let pending: AbortController | undefined;

  function selected() {
    return [...choices.values()].flatMap(({ input, run }) => (input.checked ? [run] : []));
  }

  function clearResult() {
    element("benchmark-result").hidden = true;
    element("benchmark-summary").replaceChildren();
    element("benchmark-rows").replaceChildren();
  }

  function syncSelection() {
    pending?.abort();
    pending = undefined;
    clearResult();
    const runs = selected();
    const agent = runs[0];
    for (const { input, run } of choices.values()) {
      input.disabled =
        !input.checked &&
        !!agent &&
        (run.agent_id !== agent.agent_id || runs.length >= selectionLimit);
    }
    submit.disabled = reset.disabled = !agent;
    element("benchmark-count").textContent = agent ? ` · ${count(runs.length)} selected` : "";
    message(
      "benchmark-status",
      agent ? `${count(runs.length)} / ${selectionLimit} selected · ${agent.agent_name}` : "",
    );
  }

  function clear() {
    choices.clear();
    syncSelection();
    section.hidden = true;
    section.open = false;
  }

  reset.addEventListener("click", () => {
    for (const { input } of choices.values()) input.checked = false;
    syncSelection();
    section.querySelector("summary")?.focus();
  });

  async function score() {
    const runs = selected();
    const first = runs[0];
    if (pending || !first) return;
    const controller = new AbortController();
    pending = controller;
    submit.disabled = true;
    clearResult();
    message("benchmark-status", "Scoring selection…");
    try {
      const result = await read(
        (proof) =>
          api.POST("/v1/benchmarks", {
            ...proof,
            body: { run_ids: runs.map((run) => run.run_id) },
          }),
        controller.signal,
      );
      if (pending !== controller) return;
      if (!result) {
        syncSelection();
        return;
      }
      if (result.data) {
        if (
          result.data.agent_id !== first.agent_id ||
          result.data.release_id !== first.release_id ||
          result.data.runs !== runs.length
        )
          throw new Error("Benchmark does not match the selection");
        showBenchmark(result.data);
        message("benchmark-status", `Benchmark for ${first.agent_name}`, "success");
      } else {
        message("benchmark-status", apiError(result, "A selected run is unavailable."), "error");
      }
    } catch {
      if (pending === controller)
        message("benchmark-status", "Benchmark results are unavailable. Try again.", "error");
    } finally {
      if (pending === controller) {
        pending = undefined;
        submit.disabled = false;
      }
    }
  }

  submit.addEventListener("click", () => void score());

  function choice(run: Standing) {
    const existing = choices.get(run.run_id);
    if (existing) return existing.input;
    const runs = selected();
    const input = document.createElement("input");
    input.disabled =
      runs.length >= selectionLimit || (runs.length > 0 && runs[0]?.agent_id !== run.agent_id);
    input.type = "checkbox";
    input.setAttribute("aria-label", `Include run ${run.run_id} in benchmark`);
    input.addEventListener("change", syncSelection);
    choices.set(run.run_id, { input, run });
    section.hidden = false;
    return input;
  }

  return { choice, clear };
}
