import type { components, createRangeClient } from "@ainigma/range-client";
import { validName } from "./agent-records.ts";
import { element, form, input, message, required } from "./dom.ts";
import { sameConfiguration } from "./evaluation-plan.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Agent = components["schemas"]["AgentSummary"];
export type Runner = components["schemas"]["AgentRunner"];

function sameRunner(left: Runner, right: Runner) {
  return (
    left.max_parallel_challenges === right.max_parallel_challenges &&
    left.max_parallel_repetitions === right.max_parallel_repetitions &&
    sameConfiguration(left.configuration, right.configuration)
  );
}

export function setupEvaluationAgents(
  api: ReturnType<typeof createRangeClient>,
  read: Read,
  mutate: Mutate,
  current: () => Runner | undefined,
  apply: (runner: Runner) => void,
  changed: () => void,
) {
  const agent = required("evaluation-agent", HTMLSelectElement);
  const more = required("evaluation-more-agents", HTMLButtonElement);
  const restore = required("evaluation-restore", HTMLButtonElement);
  const save = required("evaluation-save", HTMLButtonElement);
  const saveAs = required("evaluation-save-as", HTMLButtonElement);
  const dialog = required("evaluation-new-agent", HTMLDialogElement);
  const name = input("evaluation-name");
  const agents = new Map<string, Agent>();
  let loading: AbortController | undefined;
  let next: string | null = null;
  let pending: { id: string; useSaved: boolean } | undefined;
  // Refreshes can update the directory, never the revision this draft was based on.
  let reviewed: Agent | undefined;

  function selected() {
    return agents.get(agent.value);
  }

  function store(item: Agent) {
    if (!item.enabled) return;
    const config = item.runner?.configuration;
    const label = config ? [item.name, config.model, config.harness].join(" · ") : item.name;
    const option = agent.selectedOptions.item(0);
    if (option?.value === item.agent_id) option.text = label;
    else if (!agents.has(item.agent_id)) agent.add(new Option(label, item.agent_id));
    agents.set(item.agent_id, item);
  }

  function sync(runner: Runner | undefined) {
    const item = selected();
    const stale = item?.runner_revision !== reviewed?.runner_revision;
    const matches = !!(runner && item?.runner && sameRunner(runner, item.runner));
    agent.disabled = !!loading || !agents.size;
    more.hidden = !next;
    more.disabled = !!loading;
    restore.hidden = !item?.runner;
    restore.disabled = !!loading || (matches && !stale);
    save.disabled = !!loading || !runner || !item || matches || stale;
    save.textContent = item?.runner ? "Update agent" : "Save to agent";
    saveAs.disabled = !!loading || !runner;
    element("evaluation-agent-hint").textContent = !item
      ? "Choose an agent or save the settings below as a new one."
      : !item.runner
        ? "No saved settings yet. Save this configuration to reuse it."
        : matches
          ? "Using your saved settings, including trial parallelism."
          : "Changes apply to this evaluation only until you update the agent.";
  }

  // Fetch an exact ID for a history entry or a paginated selection. Never
  // substitute a different identity when the agent has been disabled.
  async function load(options: { after?: string; id?: string; useSaved?: boolean } = {}) {
    if (loading) return;
    const { after } = options;
    if (options.id) {
      pending = { id: options.id, useSaved: options.useSaved ?? false };
      reviewed = undefined;
    }
    const id = pending?.id ?? agent.value;
    const controller = new AbortController();
    loading = controller;
    changed();
    message("evaluation-agent-message", "Loading agents…");
    try {
      const reply = await read(
        (proof) => api.GET("/v1/agents", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) throw new Error("Agent directory unavailable");
      let pinned: Agent | undefined;
      if (!after && id && !reply.data.agents.some((item) => item.agent_id === id)) {
        const detail = await read(
          (proof) =>
            api.GET("/v1/agents/{agent_id}", { ...proof, params: { path: { agent_id: id } } }),
          controller.signal,
        );
        if (!detail || controller.signal.aborted) return;
        if (!detail.data && detail.response.status !== 404) throw new Error("Agent unavailable");
        pinned = detail.data?.agent;
      }
      if (!after) {
        agents.clear();
        agent.replaceChildren(new Option("Choose an agent", ""));
        if (pinned?.agent_id === id) store(pinned);
      }
      for (const item of reply.data.agents) {
        if (!after || !agents.has(item.agent_id)) store(item);
      }
      next = reply.data.next_after;
      agent.value = agents.has(id) ? id : "";
      const item = selected();
      message("evaluation-agent-message", "");
      if (after) return;
      if (id && !item) {
        message(
          "evaluation-agent-message",
          "This agent is unavailable. Choose another agent.",
          "error",
        );
        return;
      }
      reviewed ??= item;
      if (pending?.useSaved && item?.runner) apply(item.runner);
      pending = undefined;
      if (item?.runner_revision !== reviewed?.runner_revision)
        message(
          "evaluation-agent-message",
          "Saved settings changed. Restore them or save your edits as a new agent.",
          "error",
        );
    } catch {
      if (!controller.signal.aborted) {
        if (!after) {
          if (id) pending ??= { id, useSaved: false };
          agents.clear();
          next = null;
          agent.replaceChildren();
        }
        message(
          "evaluation-agent-message",
          "Agents could not be loaded. Refresh options to retry.",
          "error",
        );
      }
    } finally {
      if (loading === controller) {
        loading = undefined;
        changed();
      }
    }
  }

  function choose() {
    const item = selected();
    pending = undefined;
    reviewed = item;
    message("evaluation-agent-message", "");
    message("evaluation-save-message", "");
    if (item?.runner) apply(item.runner);
    changed();
  }

  agent.addEventListener("change", choose);
  more.addEventListener("click", () => {
    if (next) void load({ after: next });
  });
  restore.addEventListener("click", choose);

  save.addEventListener("click", () => {
    const item = selected();
    const runner = current();
    if (save.disabled || !item || !runner) return;
    const { agent_id, runner_revision } = item;
    void mutate(
      "evaluation-save",
      (proof) =>
        api.POST("/v1/agents/{agent_id}/runner", {
          ...proof,
          params: { path: { agent_id } },
          body: { runner, ...(runner_revision ? { expected_revision: runner_revision } : {}) },
        }),
      (updated, stillHere) => {
        if (!stillHere) return;
        store(updated);
        reviewed = updated;
        message(
          "evaluation-save-message",
          "Runner settings saved for " + updated.name + ".",
          "success",
        );
        changed();
      },
      "Agent unavailable.",
      undefined,
      (reply, stillHere) => {
        if (!stillHere) return;
        message(
          "evaluation-save-message",
          reply?.response.status === 409
            ? "The agent or model options changed. Refresh options to review them before saving."
            : reply
              ? apiError(reply, "Agent unavailable.")
              : "Save could not be confirmed. Refresh options to check the agent.",
          "error",
        );
      },
    );
  });

  saveAs.addEventListener("click", () => {
    message("evaluation-name-message", "");
    dialog.showModal();
  });
  element("evaluation-name-cancel").addEventListener("click", () => dialog.close());
  form("evaluation-name-form").addEventListener("submit", (event) => {
    event.preventDefault();
    const runner = current();
    if (!runner || saveAs.disabled) return;
    if (!validName(name.value)) {
      message(
        "evaluation-name-message",
        "Use 1–64 characters without control characters or surrounding spaces.",
        "error",
      );
      name.focus();
      return;
    }
    const body = { name: name.value, runner };
    dialog.close();
    void mutate(
      "evaluation-save",
      (proof) => api.POST("/v1/agents", { ...proof, body }),
      ({ agent_id }, stillHere) => {
        if (!stillHere) return;
        name.value = "";
        message("evaluation-save-message", "Saved as " + body.name + ".", "success");
        void load({ id: agent_id });
      },
      "Agent unavailable.",
      undefined,
      (reply, stillHere) => {
        if (!stillHere) return;
        message(
          "evaluation-save-message",
          !reply || reply.response.status >= 500
            ? "Save could not be confirmed. Check the agent directory before trying again."
            : reply.response.status === 409
              ? "That name is taken or the model settings are unavailable. Check the name and refresh options."
              : apiError(reply, "Agent unavailable."),
          "error",
        );
      },
    );
  });

  function clear(reset: boolean) {
    loading?.abort();
    loading = undefined;
    dialog.close();
    message("evaluation-save-message", "");
    message("evaluation-agent-message", "");
    if (!reset) return;
    agents.clear();
    next = null;
    reviewed = undefined;
    pending = undefined;
    agent.replaceChildren();
    name.value = "";
  }

  return {
    load,
    clear,
    sync,
    selected,
    get loading() {
      return !!loading;
    },
  };
}
