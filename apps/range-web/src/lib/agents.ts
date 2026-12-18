import type { components, createRangeClient } from "@ainigma/range-client";

import { agentRow, agentRunRow, keyRow, validName, runnerDescription } from "./agent-records.ts";
import { controls, element, form, input, message, required, setDetails } from "./dom.ts";
import { count } from "./format.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Agent = components["schemas"]["AgentSummary"];
type Key = components["schemas"]["KeyMetadata"];
type Issued = components["schemas"]["IssuedKey"];
type KeyAction = { mode: "rotate" | "revoke"; key: Key };
type AgentPage = { agent: Agent; next: string | null; keys: Map<string, Key> };
type CredentialReview = "pending" | "refreshed";

const operations = ["issue", "rotate", "revoke", "disable"] as const;

function keyOptions(operation: "issue" | "rotate") {
  const name = input(`${operation}-name`);
  if (name.value && !validName(name.value)) {
    message(
      `${operation}-message`,
      "Enter a key name of up to 64 characters without control characters or surrounding spaces.",
      "error",
    );
    name.focus();
    return undefined;
  }
  const days = input(`${operation}-days`);
  const expires = days.valueAsNumber;
  if (!Number.isInteger(expires) || expires < 1 || expires > 365) {
    message(`${operation}-message`, "Enter a whole number from 1 to 365 days.", "error");
    days.focus();
    return undefined;
  }
  return { ...(name.value ? { name: name.value } : {}), expires_in_days: expires };
}

export function setupAgents(
  api: ReturnType<typeof createRangeClient>,
  read: Read,
  mutate: Mutate,
  authorized: () => boolean,
  configure: (id: string) => void,
) {
  let activeAgent: string | undefined;
  let page: AgentPage | undefined;
  let nextAgent: string | null = null;
  let reading: AbortController | undefined;
  let busy = false;
  let selected: KeyAction | undefined;
  const reviewing = new Map<string, CredentialReview>();
  const agentIds = new Set<string>();

  const configureAgent = required("agent-configure", HTMLButtonElement);
  configureAgent.addEventListener("click", () => {
    if (!busy && !reading && page?.agent.enabled) configure(page.agent.agent_id);
  });
  const directoryMore = required("more-agents", HTMLButtonElement);
  const keysMore = required("more-keys", HTMLButtonElement);
  const acknowledge = required("acknowledge-issue", HTMLButtonElement);

  function clearKey() {
    const reveal = element("key-reveal");
    const selection = document.getSelection();
    if (selection?.anchorNode && reveal.contains(selection.anchorNode)) selection.removeAllRanges();
    element("key-secret").textContent = "";
    element("key-identities").replaceChildren();
    reveal.hidden = true;
    element("key-result").hidden = true;
    message("copy-message", "");
  }

  function clearAction() {
    selected = undefined;
    element("key-action").hidden = true;
    element("selected-key").replaceChildren();
    for (const id of ["rotate", "revoke"]) {
      form(id).reset();
      message(`${id}-message`, "");
    }
  }

  function syncControls() {
    const review = activeAgent ? reviewing.get(activeAgent) : undefined;
    element("issue-uncertain").hidden = !review;
    acknowledge.disabled = review !== "refreshed" || reading !== undefined;
    configureAgent.disabled = busy || !!reading || !page?.agent.enabled;
    controls("register").disabled = busy;
    for (const operation of operations) {
      controls(operation).disabled =
        busy ||
        reading !== undefined ||
        !page?.agent.enabled ||
        ((operation === "issue" || operation === "rotate") && review !== undefined);
    }
    for (const button of document.querySelectorAll<HTMLButtonElement>("[data-key-action]")) {
      button.disabled =
        busy ||
        reading !== undefined ||
        !page?.agent.enabled ||
        (button.dataset["keyAction"] === "rotate" && review !== undefined);
    }
    directoryMore.disabled = reading !== undefined;
    keysMore.disabled = reading !== undefined;
    required("refresh-agents", HTMLButtonElement).disabled = reading !== undefined;
    required("refresh-keys", HTMLButtonElement).disabled = reading !== undefined;
  }

  function clearRead() {
    reading?.abort();
    reading = undefined;
  }

  function clear() {
    clearRead();
    activeAgent = undefined;
    page = undefined;
    nextAgent = null;
    agentIds.clear();
    clearKey();
    clearAction();
    for (const id of [
      "registered-agent",
      "agent-record-content",
      "more-agents",
      "more-keys",
      "issue-card",
      "disable-card",
    ])
      element(id).hidden = true;
    for (const id of [
      "agent-rows",
      "key-rows",
      "agent-run-rows",
      "agent-identities",
      "agent-heading",
      "agent-state",
    ])
      element(id).replaceChildren();
    required("registered-agent", HTMLAnchorElement).removeAttribute("href");
    for (const id of [
      "agents",
      "agent-record",
      "agent-runs",
      "keys",
      "uncertain",
      "agent-operation",
      "register",
      ...operations,
    ])
      message(`${id}-message`, "");
    for (const id of operations) form(id).reset();
    syncControls();
  }

  async function loadDirectory(after?: string) {
    const fromMore = document.activeElement === directoryMore;
    clearRead();
    const controller = new AbortController();
    reading = controller;
    if (!after) {
      agentIds.clear();
      element("agent-rows").replaceChildren();
      directoryMore.hidden = true;
    }
    message("agents-message", "Loading agents…");
    syncControls();
    try {
      const result = await read(
        (proof) =>
          api.GET("/v1/agents", {
            ...proof,
            ...(after ? { params: { query: { after } } } : {}),
          }),
        controller.signal,
      );
      if (reading !== controller || !result) return;
      if (!result.data) {
        if ([403, 404].includes(result.response.status)) {
          agentIds.clear();
          element("agent-rows").replaceChildren();
          directoryMore.hidden = true;
        }
        message("agents-message", apiError(result, "Agent directory unavailable."), "error");
        return;
      }
      if (result.data.next_after === after) throw new Error("Repeated agent cursor");
      const rows = result.data.agents.filter((agent) => {
        if (agentIds.has(agent.agent_id)) return false;
        agentIds.add(agent.agent_id);
        return true;
      });
      element("agent-rows").append(...rows.map(agentRow));
      nextAgent = result.data.next_after;
      directoryMore.hidden = nextAgent === null;
      if (directoryMore.hidden && fromMore) element("agent-directory-heading").focus();
      message(
        "agents-message",
        agentIds.size ? `${count(agentIds.size)} agents shown.` : "No agents registered.",
      );
    } catch {
      if (reading === controller)
        message("agents-message", "Agents are unavailable. Try again.", "error");
    } finally {
      if (reading === controller) {
        reading = undefined;
        syncControls();
      }
    }
  }

  async function loadAgent(id: string, after?: string) {
    const fromMore = document.activeElement === keysMore;
    clearRead();
    const controller = new AbortController();
    reading = controller;
    if (!after) {
      page = undefined;
      clearAction();
      element("agent-record-content").hidden = true;
      element("key-rows").replaceChildren();
      element("agent-run-rows").replaceChildren();
      keysMore.hidden = true;
      if (reviewing.has(id)) reviewing.set(id, "pending");
    }
    const feedback = after ? "keys-message" : "agent-record-message";
    message(feedback, after ? "Loading more keys…" : "Loading agent details…");
    syncControls();
    try {
      const result = await read(
        (proof) =>
          api.GET("/v1/agents/{agent_id}", {
            ...proof,
            params: { path: { agent_id: id }, ...(after ? { query: { after } } : {}) },
          }),
        controller.signal,
      );
      if (reading !== controller || !result) return;
      if (!result.data) {
        if ([403, 404].includes(result.response.status)) clearKey();
        discardDetail();
        message(
          "agent-record-message",
          apiError(result, "No agent with this ID is available."),
          "error",
        );
        return;
      }
      const { agent, keys, runs, next_after } = result.data;
      if (agent.agent_id !== id || next_after === after) throw new Error("Agent record mismatch");
      const stored = page?.keys ?? new Map<string, Key>();
      if (page && page.agent.enabled !== agent.enabled) {
        stored.clear();
        element("key-rows").replaceChildren();
        clearAction();
        clearKey();
        // Access changed between pages. Reload the first page before offering actions.
        void loadAgent(id);
        return;
      }
      const newRows: HTMLLIElement[] = [];
      for (const key of keys) {
        if (stored.has(key.key_id)) continue;
        stored.set(key.key_id, key);
        newRows.push(keyRow(key, agent.enabled));
      }
      page = { agent, next: next_after, keys: stored };
      element("key-rows").append(...newRows);
      keysMore.hidden = next_after === null;
      element("agent-heading").textContent = agent.name;
      const state = element("agent-state");
      state.textContent = agent.enabled ? "Enabled" : "Disabled";
      state.dataset["state"] = agent.enabled ? "active" : "inactive";
      setDetails("agent-identities", [
        ["Agent ID", agent.agent_id],
        ["Your runner settings", runnerDescription(agent)],
      ]);
      configureAgent.hidden = !agent.enabled;
      configureAgent.textContent = agent.runner ? "Use in evaluation" : "Configure runner";
      element("agent-run-rows").replaceChildren(...runs.map(agentRunRow));
      message("agent-runs-message", runs.length ? "" : "No recent runs for this agent.");
      element("agent-record-content").hidden = false;
      if (keysMore.hidden && fromMore) element("key-history-heading").focus();
      element("issue-card").hidden = !agent.enabled;
      element("disable-card").hidden = !agent.enabled;
      if (!agent.enabled) clearKey();
      if (reviewing.has(id)) {
        reviewing.set(id, "refreshed");
        message(
          "uncertain-message",
          "A key change may have completed. Check the key IDs and status below. Revoke any inaccessible key before issuing or rotating another.",
          "error",
        );
      }
      message("agent-record-message", "");
      message(
        "keys-message",
        stored.size ? `${count(stored.size)} keys shown.` : "No keys issued.",
      );
    } catch {
      if (reading === controller) {
        discardDetail();
        message("agent-record-message", "Agent details are unavailable. Try again.", "error");
      }
    } finally {
      if (reading === controller) {
        reading = undefined;
        syncControls();
      }
    }
  }

  function discardDetail() {
    page = undefined;
    clearAction();
    element("agent-record-content").hidden = true;
    for (const id of ["key-rows", "agent-run-rows", "agent-identities", "agent-heading"])
      element(id).replaceChildren();
  }

  function showKey(data: Issued, id: string, stillHere: boolean) {
    if (!stillHere) {
      reviewing.set(id, "pending");
      if (activeAgent === id) void loadAgent(id);
      return;
    }
    setDetails("key-identities", [["Key ID", data.key_id]]);
    element("key-result").hidden = false;
    element("key-secret").textContent = data.key;
    element("key-reveal").hidden = false;
    element("secret-heading").focus();
    // Refresh metadata before allowing more writes. Keep the newly issued reveal visible.
    void loadAgent(id);
  }

  function uncertain(id: string) {
    reviewing.set(id, "pending");
    if (activeAgent !== id) return;
    clearKey();
    message(
      "agent-operation-message",
      "The key change could not be confirmed. Refreshing key history. No additional key request was sent.",
      "error",
    );
    void loadAgent(id);
  }

  function open(id?: string) {
    activeAgent = id;
    element("agent-directory").hidden = id !== undefined;
    element("agent-record").hidden = id === undefined;
    if (id) void loadAgent(id);
    else void loadDirectory();
  }

  function selectedKey(mode: "rotate" | "revoke") {
    if (busy || reading || !page?.agent.enabled || selected?.mode !== mode) return undefined;
    return page.keys.get(selected.key.key_id)?.status === "active" ? selected.key : undefined;
  }

  function showAction(mode: KeyAction["mode"], key: Key) {
    clearAction();
    selected = { mode, key };
    setDetails("selected-key", [
      ["Key name", key.name],
      ["Key ID", key.key_id],
    ]);
    const heading = element("key-action-heading");
    heading.textContent = mode === "rotate" ? "Rotate agent key" : "Revoke agent key";
    element("key-action").hidden = false;
    form("rotate").hidden = mode !== "rotate";
    form("revoke").hidden = mode !== "revoke";
    heading.focus();
  }

  element("refresh-agents").addEventListener("click", () => void loadDirectory());
  directoryMore.addEventListener("click", () => {
    if (nextAgent) void loadDirectory(nextAgent);
  });
  element("refresh-keys").addEventListener("click", () => {
    if (activeAgent) void loadAgent(activeAgent);
  });
  keysMore.addEventListener("click", () => {
    if (page?.next) void loadAgent(page.agent.agent_id, page.next);
  });
  acknowledge.addEventListener("click", () => {
    if (!activeAgent || reviewing.get(activeAgent) !== "refreshed") return;
    reviewing.delete(activeAgent);
    message("agent-operation-message", "");
    syncControls();
    element("key-history-heading").focus();
  });
  element("key-rows").addEventListener("click", (event) => {
    if (!(event.target instanceof HTMLElement) || busy || reading || !page?.agent.enabled) return;
    const button = event.target.closest("button");
    const mode = button?.dataset["keyAction"];
    const key = page.keys.get(button?.dataset["keyId"] ?? "");
    if (key?.status === "active" && (mode === "rotate" || mode === "revoke")) showAction(mode, key);
  });
  element("cancel-key-action").addEventListener("click", () => {
    clearAction();
    element("key-history-heading").focus();
  });

  form("register").addEventListener("submit", (event) => {
    event.preventDefault();
    const field = input("agent-name");
    const name = field.value;
    if (!validName(name)) {
      message(
        "register-message",
        "Enter a name of up to 64 characters without control characters or surrounding spaces.",
        "error",
      );
      field.focus();
      return;
    }
    const link = required("registered-agent", HTMLAnchorElement);
    link.hidden = true;
    void mutate(
      "register",
      (proof) => api.POST("/v1/agents", { ...proof, body: { name } }),
      (data, stillHere) => {
        if (!stillHere) return;
        form("register").reset();
        link.href = `#agents/${data.agent_id}`;
        link.hidden = false;
        message("register-message", "Agent registered.", "success");
        void loadDirectory();
      },
      "Agent unavailable.",
    );
  });

  form("issue").addEventListener("submit", (event) => {
    event.preventDefault();
    const id = page?.agent.agent_id;
    if (busy || reading || !id || !page?.agent.enabled || reviewing.has(id)) return;
    const options = keyOptions("issue");
    if (!options) return;
    clearKey();
    void mutate(
      "issue",
      (proof) =>
        api.POST("/v1/keys", {
          ...proof,
          body: { agent_id: id, ...options },
        }),
      (data, stillHere) => {
        if (stillHere) {
          form("issue").reset();
          message("issue-message", "Agent key issued.", "success");
        }
        showKey(data, id, stillHere);
      },
      "No enabled agent with this ID is available.",
      () => uncertain(id),
    );
  });

  form("rotate").addEventListener("submit", (event) => {
    event.preventDefault();
    const id = activeAgent;
    const key = selectedKey("rotate");
    if (!id || !key || reviewing.has(id) || !input("confirm-rotate").checked) return;
    const options = keyOptions("rotate");
    if (!options) return;
    clearKey();
    void mutate(
      "rotate",
      (proof) =>
        api.POST("/v1/keys/rotate", {
          ...proof,
          body: { key_id: key.key_id, ...options },
        }),
      (data, stillHere) => {
        if (stillHere)
          message("agent-operation-message", "Key rotated. The old key was revoked.", "success");
        showKey(data, id, stillHere);
      },
      "This key is no longer available for rotation.",
      () => uncertain(id),
    );
  });

  form("revoke").addEventListener("submit", (event) => {
    event.preventDefault();
    const id = activeAgent;
    const key = selectedKey("revoke");
    if (!id || !key || !input("confirm-revoke").checked) return;
    void mutate(
      "revoke",
      (proof) => api.POST("/v1/revoke", { ...proof, body: { key_id: key.key_id } }),
      (data, stillHere) => {
        if (!stillHere) return;
        if (!data.revoked)
          return message("revoke-message", "Revocation could not be confirmed.", "error");
        clearKey();
        message("agent-operation-message", "Agent key revoked.", "success");
        void loadAgent(id);
      },
      "No key with this ID is available.",
      () => {
        if (activeAgent !== id) return;
        message(
          "agent-operation-message",
          "Revocation could not be confirmed. Refreshing key history.",
          "error",
        );
        void loadAgent(id);
      },
    );
  });

  form("disable").addEventListener("submit", (event) => {
    event.preventDefault();
    const id = activeAgent;
    if (busy || reading || !id || !page?.agent.enabled || !input("confirm-disable").checked) return;
    void mutate(
      "disable",
      (proof) => api.POST("/v1/agents/disable", { ...proof, body: { agent_id: id } }),
      (data, stillHere) => {
        if (!stillHere) return;
        if (!data.disabled)
          return message("disable-message", "Disablement could not be confirmed.", "error");
        clearKey();
        form("disable").reset();
        message("agent-operation-message", "Agent disabled and keys revoked.", "success");
        void loadAgent(id);
      },
      "No agent with this ID is available.",
      () => {
        if (activeAgent !== id) return;
        message(
          "agent-operation-message",
          "Disablement could not be confirmed. Refreshing agent details.",
          "error",
        );
        void loadAgent(id);
      },
    );
  });

  element("copy-key").addEventListener("click", () => {
    const key = element("key-secret").textContent;
    if (!key || !authorized()) return;
    if (!navigator.clipboard) {
      message("copy-message", "Clipboard unavailable. Select and copy the displayed key.", "error");
      return;
    }
    const visible = () => element("key-secret").textContent === key;
    void navigator.clipboard.writeText(key).then(
      () => {
        if (visible()) message("copy-message", "Key copied.", "success");
      },
      () => {
        if (visible())
          message(
            "copy-message",
            "Clipboard unavailable. Select and copy the displayed key.",
            "error",
          );
      },
    );
  });
  element("dismiss-key").addEventListener("click", () => {
    clearKey();
    message(
      "agent-operation-message",
      "Agent key dismissed. Its key ID is available in key history.",
    );
    element("key-history-heading").focus();
  });

  return {
    open,
    clear,
    setBusy(value: boolean) {
      busy = value;
      syncControls();
    },
    reset() {
      reviewing.clear();
      busy = false;
      form("register").reset();
      clear();
    },
  };
}
