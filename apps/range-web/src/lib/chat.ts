import { chatGuide, chatTool, type ChatView, type components } from "@ainigma/range-client";
import { chatgptProviderId, createDraft, dispatch, type Draft } from "./chat-draft.ts";
import { resolveChat } from "./chat-intents.ts";
import { element, form, message, required } from "./dom.ts";
import type { View } from "./format.ts";
import { apiError, type Reply } from "./operations.ts";

type Api = components["schemas"];
type Ask = (
  command: Api["ChatCommand"],
  signal: AbortSignal,
) => Promise<Reply<Api["ChatResult"]> | undefined>;

const sections = {
  overview: ["Scoreboard", "Open Standings"],
  evaluations: ["Evaluations", "List models"],
  catalog: ["Models & harnesses", "List harnesses"],
  publish: ["Releases", "Open Agents & keys"],
  agents: ["Agents & keys", "Open Releases"],
  run: ["Run detail", "Explain cache hits"],
  standings: ["Standings", "Explain token usage"],
} as const satisfies Record<ChatView, readonly [string, string]>;

// The console supplies a section enum, never a URL, record, DOM tree or page response.
export function setupChat(
  ask: Ask,
  signedIn: () => boolean,
  loadOptions: () => void,
  showSelection: () => void,
) {
  const panel = element("chat-panel");
  const button = (id: string) => required("chat-" + id, HTMLButtonElement);
  const open = button("open");
  const settings = button("settings");
  const configuration = element("chat-configuration");
  const engine = required("chat-model", HTMLSelectElement);
  const thread = element("chat-thread");
  const chatForm = form("chat-form");
  const composer = required("chat-input", HTMLTextAreaElement);
  const send = button("send");
  const examples = element("chat-examples").querySelectorAll("button");
  const empty = createDraft({ providers: [], harnesses: [] });
  let draft = empty;
  type Options = "loading" | "unavailable" | { draft: Draft; managed: boolean };
  let options: Options = "unavailable";
  let section: ChatView = "overview";
  let pending: AbortController | undefined;
  let requests: number[] = [];

  // Keep the latest reply visible as the composer grows, unless the reader scrolled up.
  let followLatest = true;
  function showLatest() {
    followLatest = true;
    thread.scrollTop = thread.scrollHeight;
  }
  thread.addEventListener("scroll", () => {
    followLatest = thread.scrollHeight - thread.clientHeight - thread.scrollTop <= 1;
  });
  new ResizeObserver(() => {
    if (followLatest) showLatest();
  }).observe(thread);

  function append(name: string, text: string, operator = false) {
    const turn = document.createElement("p");
    const label = document.createElement("strong");
    label.textContent = name;
    turn.className = operator ? "chat-turn from-operator" : "chat-turn";
    turn.append(label, " ", text);
    thread.append(turn);
    while (thread.childElementCount > 32) thread.firstElementChild?.remove();
    showLatest();
  }

  function busy(value: boolean) {
    send.disabled = value;
    composer.readOnly = value;
    for (const example of examples) example.disabled = value;
    thread.setAttribute("aria-busy", String(value));
  }

  function cancel() {
    pending?.abort();
    pending = undefined;
    busy(false);
    message("chat-feedback", "");
  }

  function clearThread() {
    cancel();
    composer.value = "";
    thread.replaceChildren();
  }

  function modelLabel() {
    const model = draft.engine(engine.value);
    const name = element("chat-engine");
    name.textContent = name.title = model?.label ?? "Local guide";
    const hint = element("chat-mode");
    if (typeof options === "string") {
      hint.textContent =
        options === "loading"
          ? "Loading configured models…"
          : "The model catalog is unavailable. You can still use Local guide.";
      return;
    }
    if (!options.managed && engine.disabled) {
      hint.textContent = "This catalog is read-only. You can use Local guide without credits.";
      return;
    }
    hint.textContent = model
      ? "Replies use this model’s subscription or credits. Changing models clears the conversation."
      : engine.disabled
        ? "Local guide uses no credits. Connect a provider in Models & harnesses to choose a model."
        : "Local guide uses no credits. Choosing a connected model uses your plan and clears this conversation.";
  }

  function setOptions(next: Options) {
    if (engine.value) clearThread();
    else cancel();
    options = next;
    draft = typeof next === "string" ? empty : next.draft;
    const choices =
      typeof next === "string"
        ? []
        : draft.choices().model.filter(({ ref }) => {
            const provider = draft.engine(ref)?.provider;
            return (
              provider?.startsWith("compatible-") ||
              (next.managed && provider === chatgptProviderId)
            );
          });
    engine.replaceChildren(
      new Option("Local guide", ""),
      ...choices.map((item) => new Option(item.label, item.ref)),
    );
    engine.disabled = !choices.length;
    modelLabel();
  }

  function visit(view: View) {
    cancel();
    // The restricted chat API calls the console home section "overview".
    section = view === "scoreboard" ? "overview" : view;
    const [label, suggestion] = sections[section];
    element("chat-context").textContent = label;
    button("suggestion").textContent = suggestion;
  }

  function configure(show: boolean) {
    configuration.hidden = !show;
    element("chat-conversation").hidden = show;
    settings.setAttribute("aria-expanded", String(show));
    if (panel.hidden) return;
    if (show) (engine.disabled ? element("chat-manage") : engine).focus();
    else {
      showLatest();
      composer.focus({ preventScroll: true });
    }
  }

  function minimize() {
    cancel();
    panel.hidden = true;
    open.hidden = false;
    open.setAttribute("aria-expanded", "false");
    configure(false);
    if (signedIn()) open.focus({ preventScroll: true });
  }

  function reset() {
    panel.hidden = true;
    open.hidden = false;
    open.setAttribute("aria-expanded", "false");
    configure(false);
    requests = [];
    setOptions("unavailable");
    clearThread();
    engine.replaceChildren();
  }

  open.addEventListener("click", () => {
    if (!signedIn()) return;
    panel.hidden = false;
    open.hidden = true;
    open.setAttribute("aria-expanded", "true");
    if (draft === empty) loadOptions();
    configure(false);
    modelLabel();
  });
  settings.addEventListener("click", () => {
    if (signedIn()) configure(configuration.hidden === true);
  });
  button("done").addEventListener("click", () => configure(false));
  button("minimize").addEventListener("click", minimize);
  button("close").addEventListener("click", () => {
    minimize();
    clearThread();
  });
  element("chat-manage").addEventListener("click", minimize);
  panel.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    if (configuration.hidden) minimize();
    else configure(false);
  });
  engine.addEventListener("change", () => {
    if (!signedIn()) return;
    clearThread();
    modelLabel();
  });

  async function submit(raw: string) {
    if (panel.hidden || !configuration.hidden || pending || !signedIn()) return;
    const request = resolveChat(raw, draft.choices(), section);
    composer.value = "";
    composer.focus({ preventScroll: true });
    if (!request) {
      message(
        "chat-feedback",
        "I can explain console features, show options or open a section. Try “What can I do here?”",
        "error",
      );
      return;
    }
    if (typeof options === "string" && chatTool(request.intent) === "options") {
      message(
        "chat-feedback",
        options === "loading"
          ? "Loading options. Try again in a moment."
          : "The catalog is unavailable. Refresh Models & harnesses.",
      );
      return;
    }
    const now = performance.now();
    requests = requests.filter((at) => now - at < 60000);
    if (requests.length >= 12) {
      message("chat-feedback", "Please wait a minute before sending more requests.", "error");
      return;
    }
    requests.push(now);
    const controller = new AbortController();
    pending = controller;
    const valid = () => pending === controller && !controller.signal.aborted && signedIn();
    const model = draft.engine(engine.value);
    append("You", raw.trim(), true);
    busy(true);
    message("chat-feedback", model ? "Waiting for a reply…" : "");
    try {
      let text: string;
      let tool: Api["ChatTool"];
      if (model) {
        const result = await ask(
          {
            request_id: crypto.randomUUID(),
            provider: model.provider,
            model: model.model,
            intent: request.intent,
            view: section,
          },
          controller.signal,
        );
        if (!valid()) return;
        if (!result?.data) {
          const detail = result
            ? apiError(result, "This chat model is unavailable.")
            : "No reply received.";
          message("chat-feedback", detail + " No changes were made.", "error");
          return;
        }
        ({ text, tool } = result.data);
      } else {
        if (engine.value !== "") throw new Error("Missing chat model");
        text = chatGuide[request.intent];
        tool = chatTool(request.intent);
      }
      if (!valid()) return;
      const effect = dispatch(draft, request, tool);
      if (!effect) throw new Error("Unexpected chat command");
      message("chat-feedback", "");
      const detail = effect.kind === "reply" && effect.detail;
      append(
        model?.label ?? "Local guide",
        detail ? (model ? text + "\n" + detail : detail) : text,
      );
      if (effect.kind === "navigate") window.location.hash = effect.hash;
      else if (tool === "choose") showSelection();
    } catch {
      if (valid())
        message(
          "chat-feedback",
          "Couldn’t confirm the reply. Try again or choose Local guide.",
          "error",
        );
    } finally {
      if (valid()) {
        pending = undefined;
        busy(false);
      }
    }
  }

  composer.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.isComposing) return;
    event.preventDefault();
    chatForm.requestSubmit();
  });
  chatForm.addEventListener("submit", (event) => {
    event.preventDefault();
    void submit(composer.value);
  });
  for (const example of examples)
    example.addEventListener("click", () => void submit(example.textContent ?? ""));
  return { visit, reset, setOptions, cancel, isOpen: () => !panel.hidden };
}
