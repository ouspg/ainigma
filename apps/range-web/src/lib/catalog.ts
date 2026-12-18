import type { components, createRangeClient } from "@ainigma/range-client";

import { chatgptProviderId, createDraft, type Draft } from "./chat-draft.ts";
import type { ChatOption } from "./chat-intents.ts";
import { setupChat } from "./chat.ts";
import { isCatalogContinueUrl } from "./catalog-connection.ts";
import { setupConnectionFields } from "./catalog-connection-fields.ts";
import { setupModelSettings } from "./catalog-model-settings.ts";
import { parseCodexAuthInput } from "./codex-auth.ts";
import { controls as formControls, element, form, input, message, required } from "./dom.ts";
import { timestamp, type View } from "./format.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Catalog = components["schemas"]["Catalog"];
type Provider = Catalog["providers"][number];
type Harness = Catalog["harnesses"][number];
type EndpointCommand = components["schemas"]["CompatibleCommand"];
type EndpointProfile = components["schemas"]["CompatibleProfile"];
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

const endpointConfirmation: Record<EndpointCommand["action"], string> = {
  create: "Endpoint connected.",
  refresh: "Model list refreshed.",
  remove: "Endpoint disconnected.",
  rotate: "API key updated.",
  configure_endpoint: "Connection settings saved.",
  configure_model: "Model settings saved.",
};
const endpointFeedback: Partial<Record<EndpointCommand["action"], string>> = {
  rotate: "compatible-key-message",
  configure_endpoint: "compatible-connection-message",
  configure_model: "compatible-model-message",
};

function endpointDisplayName(control: HTMLInputElement, feedback: string) {
  const name = control.value.trim();
  if (/^[a-zA-Z0-9 +._()-]{1,128}$/.test(name)) return name;
  message(feedback, "Enter a name using letters, numbers, spaces or + . _ ( ) -", "error");
  control.focus();
  return undefined;
}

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
  } else {
    const status = document.createElement("span");
    status.className = "state-label";
    status.textContent = "Availability not checked";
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
  else if (
    provider.status === "discovered" ||
    (!connection && provider.status !== "external" && provider.status !== "manual")
  ) {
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
  const toolCallingSelect = required("evaluation-tool-calling", HTMLSelectElement);
  const toolControls = [
    ["http", required("evaluation-tool-http", HTMLInputElement)],
    ["shell", required("evaluation-tool-shell", HTMLInputElement)],
  ] as const;
  const selectionStatus = element("evaluation-model-status");
  const endpointSection = element("compatible-section");
  const endpointProviders = element("compatible-providers");
  const endpointForm = form("compatible-form");
  const endpointName = input("compatible-name");
  const endpointUrl = input("compatible-url");
  const endpointKey = input("compatible-key");
  const endpointKeyDialog = required("compatible-key-dialog", HTMLDialogElement);
  const endpointNewKey = input("compatible-new-key");
  const endpointConnectionDialog = required("compatible-connection-dialog", HTMLDialogElement);
  const endpointConnectionName = input("compatible-connection-name");
  const createConnectionFields = setupConnectionFields(
    "compatible-create-connection",
    "compatible-message",
  );
  const editConnectionFields = setupConnectionFields(
    "compatible-edit-connection",
    "compatible-connection-message",
  );
  const modelSettings = setupModelSettings(canEditEndpoint, changeEndpoint);
  const endpointFields = [
    formControls("compatible-form"),
    formControls("compatible-key-form"),
    formControls("compatible-connection-form"),
    formControls("compatible-model-form"),
  ];
  let endpointCreationId: string | undefined;
  let keyProfile: EndpointProfile | undefined;
  let connectionProfile: { id: string; revision: EndpointProfile["revision"] } | undefined;
  let onSelection: () => void = () => {};
  const refresh = required("refresh-catalog", HTMLButtonElement);
  const content = element("catalog-content");
  const observed = required("catalog-observed-at", HTMLTimeElement);
  const harnesses = element("catalog-harnesses");
  const providers = element("catalog-providers");
  const connection = element("catalog-chatgpt");
  const plan = element("catalog-plan-active");
  const connect = required("catalog-connect", HTMLButtonElement);
  const callbackHint = element("catalog-callback-hint");
  const importButton = required("catalog-import", HTMLButtonElement);
  const importDialog = required("catalog-import-dialog", HTMLDialogElement);
  const importForm = form("catalog-import-form");
  const importJson = required("catalog-import-json", HTMLTextAreaElement);
  const disconnect = required("catalog-disconnect", HTMLButtonElement);
  const disconnectDialog = required("catalog-disconnect-dialog", HTMLDialogElement);
  const disconnectSubmit = required("catalog-disconnect-submit", HTMLButtonElement);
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
    ["tool_calling", toolCallingSelect],
  ] as const;
  for (const [field, control] of controls) {
    control.addEventListener("change", () => {
      if (!draft || !choosing() || !signedIn()) return;
      chat.cancel();
      draft.choose(field, control.value);
      showSelection();
    });
  }
  for (const [tool, control] of toolControls) {
    control.addEventListener("change", () => {
      if (!draft || !choosing() || !signedIn()) return;
      chat.cancel();
      draft.setTool(tool, control.checked);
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
    updateSelect(
      toolCallingSelect,
      choices.tool_calling,
      choices.tool_calling.length
        ? "Choose a tool calling mode"
        : draft.selected.model
          ? "No tool calling modes"
          : "Choose a model first",
      draft.selected.tool_calling,
    );
    for (const [tool, control] of toolControls) control.checked = draft.tools.includes(tool);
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
    for (const fields of endpointFields) fields.disabled = disabled;
    for (const button of endpointProviders.querySelectorAll("button")) button.disabled = disabled;
    const status = managed?.status;
    connection.hidden = managed === undefined;
    plan.hidden = status !== "discovered";
    connect.hidden =
      status !== "sign_in_required" && status !== "unavailable" && status !== "consent_required";
    callbackHint.hidden = connect.hidden || window.location.protocol !== "https:";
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
    endpointSection.hidden = true;
    endpointProviders.replaceChildren();
    endpointKey.value = "";
    createConnectionFields.clearValues();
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

  function resetEndpointForm() {
    endpointForm.reset();
    createConnectionFields.reset();
    endpointCreationId = undefined;
  }

  function closeEndpointDialogs() {
    endpointKey.value = "";
    createConnectionFields.clearValues();
    endpointNewKey.value = "";
    endpointKeyDialog.close();
    closeConnectionSettings();
    modelSettings.close();
  }

  function reset() {
    changingConnection = false;
    pending?.abort();
    pending = undefined;
    disconnectDialog.close();
    clearImport();
    closeEndpointDialogs();
    resetEndpointForm();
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
    closeEndpointDialogs();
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
      const ownerManaged = window.isSecureContext && catalog.managed === true;
      const providerById = new Map(catalog.providers.map((provider) => [provider.id, provider]));
      const chatgpt = ownerManaged ? providerById.get(chatgptProviderId) : undefined;
      managed = ownerManaged ? { status: chatgpt?.status } : undefined;
      draft = createDraft(catalog);
      chat.setOptions({ draft, managed: ownerManaged });
      const profiles = new Map(
        catalog.profiles?.map((profile) => [`compatible-${profile.id}`, profile]),
      );
      endpointSection.hidden = catalog.profiles === undefined;
      if (endpointCreationId && profiles.has(`compatible-${endpointCreationId}`))
        resetEndpointForm();
      if (catalog.observed_at !== null) {
        observed.dateTime = catalog.observed_at;
        observed.textContent = timestamp(catalog.observed_at);
      } else observed.textContent = "No snapshot yet";
      harnesses.replaceChildren(
        ...catalog.harnesses.map((harness) => harnessCard(harness, providerById)),
      );
      element("catalog-harnesses-empty").hidden = catalog.harnesses.length > 0;
      const providerCards: HTMLElement[] = [];
      const endpointCards: HTMLElement[] = [];
      for (const provider of catalog.providers) {
        const profile = profiles.get(provider.id);
        if (profile)
          endpointCards.push(providerCard(provider, endpointControls(provider, profile)));
        else
          providerCards.push(providerCard(provider, provider === chatgpt ? connection : undefined));
      }
      providers.replaceChildren(...providerCards);
      endpointProviders.replaceChildren(...endpointCards);
      if (managed && !chatgpt) providers.after(connection);
      const empty = element("catalog-providers-empty");
      empty.hidden = providerCards.length > 0;
      empty.textContent = endpointCards.length
        ? "No other providers are configured."
        : "No providers are configured.";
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

  function endpointControls(provider: Provider, profile: EndpointProfile) {
    const connection = document.createElement("div");
    connection.className = "catalog-connection";
    const url = document.createElement("code");
    url.textContent = profile.base_url;
    const actions = document.createElement("div");
    actions.className = "button-row";
    function addAction(label: string, run: () => void, dialog = false) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "button secondary compact";
      button.textContent = label;
      button.setAttribute("aria-label", `${label} for ${provider.name}`);
      if (dialog) button.setAttribute("aria-haspopup", "dialog");
      button.addEventListener("click", () => {
        if (canEditEndpoint()) run();
      });
      actions.append(button);
    }
    addAction("Refresh models", () => changeEndpoint({ action: "refresh", profile: profile.id }));
    addAction(
      "Connection settings",
      () => {
        connectionProfile = { id: profile.id, revision: profile.revision };
        endpointConnectionName.value = provider.name;
        element("compatible-connection-url").textContent = profile.base_url;
        editConnectionFields.reset(profile.connection, profile.header_names);
        message("compatible-connection-message", "");
        endpointConnectionDialog.showModal();
      },
      true,
    );
    addAction(
      "Update API key",
      () => {
        keyProfile = profile;
        element("compatible-key-url").textContent = profile.base_url;
        message("compatible-key-message", "");
        endpointKeyDialog.showModal();
      },
      true,
    );
    if (provider.models.length) {
      addAction(
        "Model settings",
        () => modelSettings.open(profile.id, profile.revision, provider.models),
        true,
      );
    }
    addAction("Disconnect", () => {
      if (
        window.confirm(
          `Disconnect ${provider.name}? This removes its saved key and ends access for pending runs.`,
        )
      )
        changeEndpoint({ action: "remove", profile: profile.id });
    });
    connection.append(url, actions);
    return connection;
  }

  function canEditEndpoint() {
    return !endpointSection.hidden && !busy() && isOpen() && signedIn();
  }

  function changeEndpoint(body: EndpointCommand) {
    if (!canEditEndpoint()) return;
    const feedback = endpointFeedback[body.action] ?? "compatible-message";
    changingConnection = true;
    void mutate(
      "compatible",
      (proof) => api.POST("/v1/catalog/compatible", { ...proof, body }),
      (_, stillOnView) => {
        changingConnection = false;
        if (body.action === "create") resetEndpointForm();
        closeEndpointDialogs();
        if (stillOnView) {
          const confirmation =
            body.action === "rotate" && !body.api_key
              ? "API key removed. Model discovery works without it."
              : endpointConfirmation[body.action];
          message("compatible-message", confirmation, "success");
          element("compatible-message").focus();
        }
        clearContent();
        void load();
      },
      "Endpoint not found.",
      undefined,
      (result, stillOnView) => {
        changingConnection = false;
        if (!stillOnView) return;
        if (
          result?.error?.error === "conflict" &&
          (body.action === "configure_endpoint" || body.action === "configure_model")
        ) {
          message(
            feedback,
            "This endpoint changed while the settings were open. Cancel, refresh the catalog and reopen the settings.",
            "error",
          );
          return;
        }
        message(
          feedback,
          result
            ? apiError(result, "Endpoint not found.")
            : "Could not confirm the change. Check the catalog before trying again.",
          "error",
        );
      },
    );
    if (feedback !== "compatible-message") {
      message("compatible-message", "");
      message(feedback, "Working…");
    }
  }

  endpointForm.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!canEditEndpoint()) return;
    const name = endpointDisplayName(endpointName, "compatible-message");
    if (!name) return;
    const options = createConnectionFields.read();
    if (!options) return;
    const baseUrl = endpointUrl.value.trim().replace(/\/+$/, "");
    const apiKey = endpointKey.value.trim();
    endpointKey.value = "";
    createConnectionFields.clearValues();
    endpointCreationId ??= crypto.randomUUID().replaceAll("-", "");
    changeEndpoint({
      action: "create",
      profile: endpointCreationId,
      name,
      base_url: baseUrl,
      ...(apiKey ? { api_key: apiKey } : {}),
      ...(Object.keys(options.connection).length ? { connection: options.connection } : {}),
      ...(options.headers.length ? { headers: Object.fromEntries(options.headers) } : {}),
    });
  });

  for (const dialog of [endpointKeyDialog, endpointConnectionDialog, modelSettings.dialog]) {
    dialog.addEventListener("cancel", (event) => {
      if (busy()) event.preventDefault();
      else if (dialog === endpointKeyDialog) endpointNewKey.value = "";
      else if (dialog === endpointConnectionDialog) editConnectionFields.clearValues();
    });
  }
  required("compatible-key-cancel", HTMLButtonElement).addEventListener("click", () => {
    endpointNewKey.value = "";
    endpointKeyDialog.close();
  });
  endpointKeyDialog.addEventListener("close", () => {
    if (endpointKeyDialog.open) return;
    keyProfile = undefined;
    endpointNewKey.value = "";
    message("compatible-key-message", "");
  });
  form("compatible-key-form").addEventListener("submit", (event) => {
    event.preventDefault();
    if (!endpointKeyDialog.open || !keyProfile || !canEditEndpoint()) return;
    const apiKey = endpointNewKey.value.trim();
    endpointNewKey.value = "";
    if (!apiKey) {
      message("compatible-key-message", "Enter the new API key.", "error");
      endpointNewKey.focus();
      return;
    }
    changeEndpoint({ action: "rotate", profile: keyProfile.id, api_key: apiKey });
  });
  required("compatible-key-remove", HTMLButtonElement).addEventListener("click", () => {
    if (!endpointKeyDialog.open || !keyProfile || !canEditEndpoint()) return;
    if (
      !window.confirm(
        "Remove the saved API key? Ainigma will first verify model discovery without it.",
      )
    )
      return;
    endpointNewKey.value = "";
    changeEndpoint({ action: "rotate", profile: keyProfile.id });
  });

  function closeConnectionSettings() {
    editConnectionFields.clearValues();
    endpointConnectionDialog.close();
  }

  required("compatible-connection-cancel", HTMLButtonElement).addEventListener(
    "click",
    closeConnectionSettings,
  );
  endpointConnectionDialog.addEventListener("close", () => {
    if (endpointConnectionDialog.open) return;
    editConnectionFields.reset();
    connectionProfile = undefined;
    message("compatible-connection-message", "");
  });
  form("compatible-connection-form").addEventListener("submit", (event) => {
    event.preventDefault();
    if (!endpointConnectionDialog.open || !connectionProfile || !canEditEndpoint()) return;
    const name = endpointDisplayName(endpointConnectionName, "compatible-connection-message");
    if (!name) return;
    const options = editConnectionFields.read();
    if (!options) return;
    const changes = [...options.headers, ...options.removals];
    editConnectionFields.clearValues();
    changeEndpoint({
      action: "configure_endpoint",
      profile: connectionProfile.id,
      ...(connectionProfile.revision ? { expected_revision: connectionProfile.revision } : {}),
      name,
      connection: options.connection,
      ...(changes.length ? { headers: Object.fromEntries<string | null>(changes) } : {}),
    });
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
