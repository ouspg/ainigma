import type { components, createRangeClient } from "@ainigma/range-client";

import { chatgptProviderId, createDraft, type Draft } from "./chat-draft.ts";
import type { ChatOption } from "./chat-intents.ts";
import { setupChat } from "./chat.ts";
import { isCatalogContinueUrl } from "./catalog-connection.ts";
import { parseCodexAuthInput } from "./codex-auth.ts";
import { element, form, message, required } from "./dom.ts";
import { timestamp, type View } from "./format.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Catalog = components["schemas"]["Catalog"];
type Provider = Catalog["providers"][number];
type Harness = Catalog["harnesses"][number];
type EndpointCommand = components["schemas"]["CompatibleCommand"];
type Action = "connect" | "refresh" | "disconnect";
type CodexAuth = components["schemas"]["CodexAuth"];

const providerStatus: Record<Provider["status"], string> = {
  discovered: "Discovered",
  sign_in_required: "Sign-in required",
  unavailable: "Unavailable",
  consent_required: "Plan access off",
  limited: "Usage limit reached",
  external: "Separate setup",
  manual: "Manual handoff",
};

function harnessCard(harness: Harness, providers: ReadonlyMap<string, Provider>) {
  const card = document.createElement("li");
  card.className = "card catalog-harness";
  const heading = document.createElement("h3");
  heading.textContent = harness.name;
  const id = document.createElement("code");
  id.className = "catalog-id";
  id.textContent = harness.id;
  const connections = document.createElement("p");
  connections.className = "hint";
  const providerNames = harness.provider_ids.map(
    (providerId) => providers.get(providerId)?.name ?? providerId,
  );
  connections.textContent = providerNames.length
    ? `Uses ${providerNames.join(", ")}`
    : "No providers configured.";
  card.append(heading, id);
  if (harness.available !== undefined) {
    const status = document.createElement("span");
    status.className = "state-label";
    status.textContent = harness.available ? "Detected" : "Unavailable on this host";
    card.append(" ", status);
  }
  card.append(connections);
  return card;
}

function modelTable(provider: Provider) {
  const table = document.createElement("table");
  table.className = "catalog-models";
  const caption = table.createCaption();
  caption.className = "sr-only";
  caption.textContent = `${provider.name} models`;
  const labels = table.createTHead().insertRow();
  for (const label of ["Model", "Thinking levels"]) {
    const heading = document.createElement("th");
    heading.scope = "col";
    heading.textContent = label;
    labels.append(heading);
  }

  const body = table.createTBody();
  for (const model of provider.models) {
    const row = body.insertRow();
    const identity = document.createElement("th");
    identity.scope = "row";
    const name = document.createElement("strong");
    name.textContent = model.name;
    const id = document.createElement("code");
    id.className = "catalog-id";
    id.textContent = model.id;
    identity.append(name);
    if (model.name !== model.id) identity.append(id);
    if (model.is_default) {
      const badge = document.createElement("span");
      badge.className = "state-label catalog-default";
      badge.textContent = "Default model";
      identity.append(badge);
    }

    row.append(identity);
    const settings = row.insertCell();
    if (!model.efforts.length) {
      settings.textContent = "Provider default";
      continue;
    }

    const efforts = document.createElement("ul");
    efforts.className = "catalog-efforts";
    efforts.setAttribute("role", "list");
    for (const effort of model.efforts) {
      const item = document.createElement("li");
      item.textContent = effort === model.default_effort ? effort + " (default)" : effort;
      if (effort === model.default_effort) item.className = "catalog-default";
      efforts.append(item);
    }
    settings.append(efforts);
    if (model.default_effort === null) {
      const unknown = document.createElement("p");
      unknown.className = "hint catalog-effort-note";
      unknown.textContent = "Default unknown";
      settings.append(unknown);
    }
  }
  return table;
}

function providerCard(provider: Provider, connection?: HTMLElement) {
  const card = document.createElement("article");
  card.className = "card catalog-provider";
  const header = document.createElement("header");
  header.className = "section-header";
  const identity = document.createElement("div");
  const name = document.createElement("h3");
  name.textContent = provider.name;
  const id = document.createElement("code");
  id.className = "catalog-id";
  id.textContent = provider.id;
  identity.append(name, id);
  const state = document.createElement("span");
  state.className = "state-label";
  state.dataset["state"] = provider.status;
  state.textContent = providerStatus[provider.status];
  header.append(identity, state);
  card.append(header);
  if (provider.id === chatgptProviderId) {
    const summary = document.createElement("p");
    summary.className = "hint catalog-provider-summary";
    summary.textContent =
      "One browser sign-in authorizes your ChatGPT subscription for direct model inference and the harnesses that use this provider. Ainigma encrypts your authorization in Supabase Vault.";
    card.append(summary);
  }
  if (connection) card.append(connection);
  if (provider.models.length > 10) {
    const scroller = document.createElement("div");
    scroller.className = "catalog-model-scroll";
    scroller.tabIndex = 0;
    scroller.setAttribute("role", "region");
    scroller.setAttribute("aria-label", provider.name + " models");
    scroller.append(modelTable(provider));
    card.append(scroller);
  } else if (provider.models.length) card.append(modelTable(provider));
  else if (!connection && provider.status !== "external" && provider.status !== "manual") {
    const empty = document.createElement("p");
    empty.className = "hint catalog-provider-empty";
    empty.textContent = "No models reported.";
    card.append(empty);
  }
  return card;
}

function updateSelect(
  control: HTMLSelectElement,
  choices: readonly ChatOption[],
  placeholder: string,
  selected = "",
) {
  if (
    control.options[0]?.text !== placeholder ||
    control.length !== choices.length + 1 ||
    choices.some(({ ref }, index) => control.options[index + 1]?.value !== ref)
  ) {
    const prompt = new Option(placeholder, "");
    prompt.disabled = true;
    control.replaceChildren(prompt, ...choices.map(({ label, ref }) => new Option(label, ref)));
  }
  control.value = selected;
  control.disabled = choices.length === 0;
}

export function setupCatalog(
  api: ReturnType<typeof createRangeClient>,
  read: Read,
  mutate: Mutate,
  signedIn: () => boolean,
) {
  const chat = setupChat(
    (body, signal) => read((proof) => api.POST("/v1/catalog/chat", { ...proof, body }), signal),
    signedIn,
    () => void load(),
    showSelection,
  );
  const undo = required("evaluation-undo", HTMLButtonElement);
  const modelSelect = required("evaluation-model", HTMLSelectElement);
  const harnessSelect = required("evaluation-harness", HTMLSelectElement);
  const effortSelect = required("evaluation-effort", HTMLSelectElement);
  const selectionStatus = element("evaluation-model-status");
  const endpointForm = form("compatible-form");
  const profile = required("compatible-profile", HTMLSelectElement);
  const endpointName = required("compatible-name", HTMLInputElement);
  const endpointInfo = element("compatible-info");
  const endpointSave = required("compatible-save", HTMLButtonElement);
  let onSelection: () => void = () => {};
  const refresh = required("refresh-catalog", HTMLButtonElement);
  const content = element("catalog-content");
  const observed = required("catalog-observed-at", HTMLTimeElement);
  const harnesses = element("catalog-harnesses");
  const providers = element("catalog-providers");
  const connection = element("catalog-chatgpt");
  const plan = element("catalog-plan-active");
  const connect = required("catalog-connect", HTMLButtonElement);
  const importButton = required("catalog-import", HTMLButtonElement);
  const importDialog = required("catalog-import-dialog", HTMLDialogElement);
  const importForm = form("catalog-import-form");
  const importJson = required("catalog-import-json", HTMLTextAreaElement);
  const disconnect = required("catalog-disconnect", HTMLButtonElement);
  const disconnectDialog = required("catalog-disconnect-dialog", HTMLDialogElement);
  const disconnectSubmit = required("catalog-disconnect-submit", HTMLButtonElement);
  const localConsole = window.location.origin === "http://localhost:55410";
  let pending: AbortController | undefined;
  let managed: { status: Provider["status"] | undefined } | undefined;
  let mutationBusy = false;
  let changingConnection = false;

  let draft: Draft | undefined;
  const isOpen = () => window.location.hash === "#catalog";
  const choosing = () => location.hash === "#evaluations";
  const busy = () => mutationBusy || pending !== undefined;

  // Evaluations and chat both operate on this one tab-local selection.
  const controls = [
    ["model", modelSelect],
    ["harness", harnessSelect],
    ["effort", effortSelect],
  ] as const;
  for (const [field, control] of controls) {
    control.addEventListener("change", () => {
      if (!draft || !choosing() || !signedIn()) return;
      chat.cancel();
      draft.choose(field, control.value);
      showSelection();
    });
  }

  function showSelection() {
    if (!draft) return;
    undo.disabled = !draft.canUndo;
    const choices = draft.choices();
    updateSelect(
      modelSelect,
      choices.model,
      choices.model.length ? "Choose a model" : "No models available",
      draft.selected.model,
    );
    updateSelect(
      harnessSelect,
      choices.harness,
      choices.harness.length ? "Choose a harness" : "No compatible harnesses",
      draft.selected.harness,
    );
    updateSelect(
      effortSelect,
      choices.effort,
      choices.effort.length ? "Choose a thinking level" : "Choose a model first",
      draft.selected.effort,
    );
    selectionStatus.textContent = choices.model.length
      ? ""
      : "Connect a model provider to start an evaluation.";
    onSelection();
  }

  undo.addEventListener("click", () => {
    if (!draft || !choosing() || !signedIn()) return;
    chat.cancel();
    draft.undo();
    showSelection();
  });

  function syncControls() {
    const disabled = busy();
    for (const button of [refresh, connect, importButton, disconnect])
      button.setAttribute("aria-disabled", String(disabled));
    disconnectSubmit.disabled = disabled;
    importJson.disabled = disabled;
    required("catalog-import-submit", HTMLButtonElement).disabled = disabled;
    required("compatible-fields", HTMLFieldSetElement).disabled = disabled;
    for (const button of providers.querySelectorAll<HTMLButtonElement>("[data-endpoint]"))
      button.disabled = disabled;
    const status = managed?.status;
    connection.hidden = managed === undefined;
    plan.hidden = status !== "discovered";
    connect.hidden =
      status !== "sign_in_required" && status !== "unavailable" && status !== "consent_required";
    connect.textContent =
      status === "consent_required" ? "Enable ChatGPT plan access" : "Continue with ChatGPT";
    importButton.hidden = status === undefined || status === "discovered";
    disconnect.hidden = status !== "discovered" && status !== "unavailable" && status !== "limited";
  }

  function setBusy(value: boolean) {
    mutationBusy = value;
    syncControls();
  }

  function clearContent() {
    draft = undefined;
    chat.setOptions("loading");
    undo.disabled = true;
    content.hidden = true;
    for (const [, control] of controls) {
      control.replaceChildren();
      control.disabled = true;
    }
    endpointForm.hidden = true;
    profile.replaceChildren();
    endpointName.value = "";
    profile.onchange = null;
    selectionStatus.textContent = "";
    onSelection();
    observed.removeAttribute("datetime");
    observed.textContent = "";
    harnesses.replaceChildren();
    providers.replaceChildren();
    managed = undefined;
    syncControls();
  }

  function clearImport() {
    if (importDialog.open) importDialog.close();
    importJson.value = "";
    message("catalog-import-message", "");
  }

  function reset() {
    changingConnection = false;
    pending?.abort();
    pending = undefined;
    disconnectDialog.close();
    clearImport();
    message("catalog-connection-message", "");
    message("compatible-message", "");
    message("catalog-message", "");
    clearContent();
    chat.reset();
  }

  function visit(section: View) {
    chat.visit(section);
    message("compatible-message", "");
    disconnectDialog.close();
    clearImport();
    message("catalog-connection-message", "");
    if (pending) {
      pending.abort();
      pending = undefined;
      syncControls();
    }
    if (!draft && (section === "catalog" || section === "evaluations" || chat.isOpen()))
      void load();
  }

  async function load() {
    // Never repopulate the picker from a snapshot taken during a connection change.
    if (pending || changingConnection || !(isOpen() || choosing() || chat.isOpen()) || !signedIn())
      return;
    const controller = new AbortController();
    const isCurrent = () => pending === controller && signedIn();
    pending = controller;
    clearContent();
    message("catalog-message", "Loading catalog…");
    selectionStatus.textContent = "Loading models…";
    try {
      const result = await read((proof) => api.GET("/v1/catalog", proof), controller.signal);
      if (!isCurrent() || !result) return;
      const catalog = result.data;
      if (!catalog) {
        message("catalog-message", apiError(result, "The catalog is unavailable."), "error");
        return;
      }
      const ownerManaged = localConsole && catalog.managed === true;
      const providerById = new Map(catalog.providers.map((provider) => [provider.id, provider]));
      const chatgpt = ownerManaged ? providerById.get(chatgptProviderId) : undefined;
      managed = ownerManaged ? { status: chatgpt?.status } : undefined;
      draft = createDraft(catalog);
      chat.setOptions({ draft, managed: ownerManaged });
      configureEndpoints(catalog.profiles ?? [], providerById);
      if (catalog.observed_at !== null) {
        observed.dateTime = catalog.observed_at;
        observed.textContent = timestamp(catalog.observed_at);
      } else observed.textContent = "No snapshot yet";
      harnesses.replaceChildren(
        ...catalog.harnesses.map((harness) => harnessCard(harness, providerById)),
      );
      element("catalog-harnesses-empty").hidden = catalog.harnesses.length > 0;
      providers.replaceChildren(
        ...catalog.providers.map((provider) =>
          providerCard(
            provider,
            provider === chatgpt ? connection : endpointControls(provider, catalog.profiles ?? []),
          ),
        ),
      );
      if (managed && !chatgpt) providers.after(connection);
      element("catalog-providers-empty").hidden = catalog.providers.length > 0;
      showSelection();
      content.hidden = false;
      message("catalog-message", "");
    } catch {
      if (isCurrent())
        message("catalog-message", "The catalog could not be loaded. Try refreshing.", "error");
    } finally {
      if (pending === controller) {
        pending = undefined;
        if (!draft) {
          selectionStatus.textContent = "Models unavailable. Refresh options to try again.";
          chat.setOptions("unavailable");
        }
        syncControls();
      }
    }
  }

  function configureEndpoints(
    profiles: NonNullable<Catalog["profiles"]>,
    byId: ReadonlyMap<string, Provider>,
  ) {
    endpointInfo.textContent = profiles.length
      ? "Select an approved endpoint. The server retrieves its key from Supabase Vault to discover models."
      : "No approved endpoints. Add a profile on the host and provision its key in Supabase Vault.";
    endpointForm.hidden = !profiles.length;
    profile.replaceChildren(
      ...profiles.map(({ base_url, id }) => new Option(base_url + " (" + id + ")", id)),
    );
    function selectProfile() {
      const saved = byId.get("compatible-" + profile.value);
      endpointName.value = saved?.name ?? profile.value;
      endpointSave.textContent = saved
        ? "Save and rediscover models"
        : "Connect and discover models";
    }
    profile.onchange = selectProfile;
    selectProfile();
  }

  function endpointControls(provider: Provider, profiles: NonNullable<Catalog["profiles"]>) {
    const entry = profiles.find((item) => "compatible-" + item.id === provider.id);
    if (!entry) return undefined;
    const controls = document.createElement("div");
    controls.className = "button-row catalog-connection";
    const url = document.createElement("code");
    url.textContent = entry.base_url;
    controls.append(url);
    for (const action of ["refresh", "remove"] as const) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "button secondary compact";
      button.dataset["endpoint"] = action;
      button.textContent = action === "remove" ? "Disconnect" : "Refresh models";
      button.addEventListener("click", () => {
        if (
          action === "remove" &&
          !window.confirm(
            "Disconnect " + provider.name + "? Pending runs will lose access to this endpoint.",
          )
        )
          return;
        changeEndpoint({ action, profile: entry.id });
      });
      controls.append(button);
    }
    return controls;
  }

  function changeEndpoint(body: EndpointCommand) {
    if (busy() || !isOpen() || !signedIn()) return;
    changingConnection = true;
    const done = (stillOnView: boolean, detail: string, error = false) => {
      changingConnection = false;
      if (stillOnView) message("compatible-message", detail, error ? "error" : "success");
      if (!error || !draft) {
        clearContent();
        void load();
      }
    };
    void mutate(
      "compatible",
      (proof) => api.POST("/v1/catalog/compatible", { ...proof, body }),
      (_, stillOnView) =>
        done(
          stillOnView,
          body.action === "remove"
            ? "Endpoint disconnected."
            : "Endpoint saved. The model list is up to date.",
        ),
      "Endpoint not found.",
      undefined,
      (result, stillOnView) =>
        done(
          stillOnView,
          result
            ? apiError(result, "Endpoint not found.")
            : "Could not confirm the change. Refresh the catalog.",
          true,
        ),
    );
  }

  endpointForm.addEventListener("submit", (event) => {
    event.preventDefault();
    const name = endpointName.value.trim();
    if (!/^[a-zA-Z0-9 +._()-]{1,128}$/.test(name)) {
      message(
        "compatible-message",
        "Enter a name using letters, numbers, spaces or + . _ ( ) -",
        "error",
      );
      endpointName.focus();
      return;
    }
    changeEndpoint({ action: "save", profile: profile.value, name });
  });
  required("evaluation-options-refresh", HTMLButtonElement).addEventListener("click", () => {
    if (!busy() && choosing()) void load();
  });

  function canDisconnect() {
    return !busy() && isOpen() && !disconnect.hidden;
  }

  function importConnection(auth: CodexAuth) {
    if (!managed || busy() || !isOpen() || !signedIn()) return;
    changingConnection = true;
    void mutate(
      "catalog-connection",
      (proof) => api.POST("/v1/catalog/connection", { ...proof, body: { action: "import", auth } }),
      (_result, stillOnView) => {
        changingConnection = false;
        if (!stillOnView) return void load();
        clearImport();
        message(
          "catalog-connection-message",
          "ChatGPT connected from the imported login.",
          "success",
        );
        void load();
      },
      "The ChatGPT login could not be imported.",
      undefined,
      (result, stillOnView) => {
        changingConnection = false;
        if (!stillOnView) return void load();
        message("catalog-connection-message", "");
        const detail =
          result?.error?.error === "invalid_input"
            ? "The server rejected this Codex login. Check that the file is complete and current."
            : result
              ? apiError(result, "The ChatGPT login could not be imported.")
              : "The ChatGPT login could not be confirmed. Check the connection and try again.";
        message("catalog-import-message", detail, "error");
      },
    );
  }

  function changeConnection(action: Action) {
    if (!managed || busy() || !isOpen() || !signedIn()) return;
    changingConnection = true;
    clearContent();
    void mutate(
      "catalog-connection",
      (proof) => api.POST("/v1/catalog/connection", { ...proof, body: { action } }),
      (result, stillOnView) => {
        changingConnection = false;
        if (!stillOnView) return void load();
        if (action === "connect") {
          if (!result.revocation_unconfirmed && isCatalogContinueUrl(result.continue_url))
            window.location.assign(result.continue_url);
          else {
            message("catalog-connection-message", "ChatGPT sign-in could not be started.", "error");
            void load();
          }
          return;
        }
        if (action === "disconnect") {
          message(
            "catalog-connection-message",
            result.revocation_unconfirmed
              ? "Disconnected from this host. ChatGPT revocation could not be confirmed. Check Sign in with ChatGPT under Security and login in your ChatGPT settings."
              : "ChatGPT disconnected.",
            result.revocation_unconfirmed ? "error" : "success",
          );
        } else message("catalog-connection-message", "");
        void load();
      },
      "The ChatGPT connection is unavailable.",
      undefined,
      (result, stillOnView) => {
        changingConnection = false;
        if (!stillOnView) return void load();
        const detail = result
          ? apiError(result, "The ChatGPT connection is unavailable.")
          : "The ChatGPT connection change could not be confirmed.";
        message("catalog-connection-message", detail, "error");
        void load();
      },
    );
  }

  refresh.addEventListener("click", () => {
    if (busy() || !isOpen()) return;
    if (managed) changeConnection("refresh");
    else void load();
  });
  connect.addEventListener("click", () => {
    if (!connect.hidden) changeConnection("connect");
  });
  importButton.addEventListener("click", () => {
    if (busy() || importButton.hidden || !isOpen() || !signedIn()) return;
    message("catalog-import-message", "");
    importDialog.showModal();
    importJson.focus();
  });
  required("catalog-import-cancel", HTMLButtonElement).addEventListener("click", () => {
    clearImport();
    importButton.focus();
  });
  importDialog.addEventListener("close", () => {
    importJson.value = "";
    message("catalog-import-message", "");
  });
  importForm.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!importDialog.open || !managed || busy() || !isOpen() || !signedIn()) return;
    const parsed = parseCodexAuthInput(importJson.value);
    if (!parsed.ok) {
      message("catalog-import-message", parsed.error, "error");
      importJson.focus();
      return;
    }
    message("catalog-import-message", "Validating and saving login…");
    importConnection(parsed.auth);
  });
  disconnect.addEventListener("click", () => {
    if (canDisconnect()) disconnectDialog.showModal();
  });
  required("catalog-keep-connection", HTMLButtonElement).addEventListener("click", () =>
    disconnectDialog.close(),
  );
  form("catalog-confirm-disconnect").addEventListener("submit", (event) => {
    event.preventDefault();
    if (!disconnectDialog.open || !canDisconnect()) return;
    disconnectDialog.close();
    refresh.focus();
    changeConnection("disconnect");
  });
  return {
    visit,
    reset,
    setBusy,
    getDraft: () => draft,
    onSelection(callback: () => void) {
      onSelection = callback;
    },
  };
}
