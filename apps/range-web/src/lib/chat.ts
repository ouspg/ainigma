import { chatGuide, chatTool, type ChatView, type components } from "@ainigma/range-client";
import { chatgptProviderId, createDraft, dispatch, type Draft } from "./chat-draft.ts";
import { resolveChat, type Resolved } from "./chat-intents.ts";
import {
  chatMessageLimit,
  messageError,
  modelToolRequest,
  rememberChat,
  withChatHistory,
  type ChatPair,
} from "./chat-message.ts";
import { element, form, message, required } from "./dom.ts";
import { parseRoute, uuid, type View } from "./format.ts";
import { apiError, type Reply } from "./operations.ts";

type Api = components["schemas"];
type Ask = (
  command: Api["ChatCommand"],
  signal: AbortSignal,
) => Promise<Reply<Api["ChatResult"]> | undefined>;
type Model = NonNullable<ReturnType<Draft["engine"]>>;
type Exchange = { text: string; node: HTMLDivElement };
type Tool = Exclude<Api["ChatTool"], "reply">;

const sections = {
  overview: ["Scoreboard", "Open Evaluations"],
  evaluations: ["Evaluations", "List models"],
  catalog: ["Models & harnesses", "List harnesses"],
  publish: ["Releases", "Open Agents & keys"],
  agents: ["Agents & keys", "Open Releases"],
  run: ["Run detail", "Explain cache hits"],
  standings: ["Scoreboard", "Explain token usage"],
} as const satisfies Record<ChatView, readonly [string, string]>;

function chatView(view: View): ChatView {
  return view === "scoreboard" ? "overview" : view;
}

function chatError(result: Reply<Api["ChatResult"]>) {
  if (result.response.status !== 503)
    return apiError(result, "This chat model is unavailable.", "completion");
  const reference = result.response.headers.get("X-Request-ID");
  return reference && reference === reference.toLowerCase() && uuid.test(reference)
    ? `Chat couldn’t get a reply (503). Reference ${reference}.`
    : "Chat couldn’t get a reply (503).";
}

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
  const conversation = element("chat-conversation");
  const engine = required("chat-model", HTMLSelectElement);
  const pickModel = button("pick-model");
  const thread = element("chat-thread");
  const chatForm = form("chat-form");
  const composer = required("chat-input", HTMLTextAreaElement);
  // The browser measures UTF-16 code units. Allow up to two units per code point.
  composer.maxLength = chatMessageLimit * 2;
  const send = button("send");
  const stop = button("stop");
  const retryButton = button("retry");
  const confirmButton = button("confirm-navigation");
  const examples = element("chat-examples").querySelectorAll("button");
  const empty = createDraft({ providers: [], harnesses: [] });
  let draft = empty;
  type Options = "loading" | "unavailable" | { draft: Draft; managed: boolean };
  let options: Options = "unavailable";
  let section: ChatView = "overview";
  let pending: { controller: AbortController; exchange: Exchange } | undefined;
  let retry: Exchange | undefined;
  let confirmNavigation: (() => void) | undefined;
  let history: ChatPair[] = [];

  // Keep the latest reply visible as the composer grows, unless the reader scrolled up.
  let followLatest = true;
  let pinnedTop = 0;
  function showLatest() {
    followLatest = true;
    thread.scrollTop = thread.scrollHeight;
    pinnedTop = thread.scrollTop;
  }
  thread.addEventListener("scroll", () => {
    // The pending indicator can shrink the transcript before a programmatic
    // scroll event arrives. Only a move up should disengage auto-scroll.
    const bottom = thread.scrollHeight - thread.clientHeight - thread.scrollTop <= 1;
    if (bottom) {
      pinnedTop = thread.scrollTop;
      followLatest = true;
    } else if (thread.scrollTop < pinnedTop) {
      followLatest = false;
    }
  });
  new ResizeObserver(() => {
    if (followLatest) showLatest();
  }).observe(thread);

  function append(exchange: Exchange, kind: string, name: string, text: string) {
    const turn = document.createElement("p");
    const label = document.createElement("strong");
    label.textContent = name;
    turn.className = "chat-turn " + kind;
    turn.append(label, text);
    exchange.node.append(turn);
    if (followLatest) showLatest();
  }

  function startExchange(text: string): Exchange {
    const node = document.createElement("div");
    node.className = "chat-exchange";
    thread.append(node);
    const exchange = { text, node };
    append(exchange, "from-operator", "You", text);
    while (thread.childElementCount > 16) thread.firstElementChild?.remove();
    showLatest();
    return exchange;
  }

  function syncControls() {
    const busy = pending !== undefined;
    send.hidden = busy;
    stop.hidden = !busy;
    retryButton.hidden = busy || retry === undefined;
    confirmButton.hidden = busy || confirmNavigation === undefined;
    for (const example of examples) example.disabled = busy;
    thread.setAttribute("aria-busy", String(busy));
  }

  function cancel() {
    confirmNavigation = undefined;
    if (pending) {
      pending.controller.abort();
      retry = pending.exchange;
      pending = undefined;
      message("chat-feedback", "Stopped waiting. The provider may still finish the request.");
    }
    syncControls();
  }

  function clearThread() {
    pending?.controller.abort();
    pending = undefined;
    retry = undefined;
    confirmNavigation = undefined;
    history = [];
    composer.value = "";
    thread.replaceChildren();
    syncControls();
    message("chat-feedback", "");
  }

  function modelLabel() {
    const model = draft.engine(engine.value);
    const name = element("chat-engine");
    name.textContent = name.title = model?.label ?? "Local guide";
    pickModel.hidden = model !== undefined;
    element("chat-billing").hidden = model === undefined;
    conversation.dataset["engine"] = model ? "model" : "local";
    composer.placeholder = model ? "Type a message…" : "Ask Local guide…";
    element("chat-privacy").textContent = model
      ? "Sends your message, up to four recent message and reply pairs, and the section to your provider."
      : "Local guide runs in this tab.";
    const hint = element("chat-mode");
    if (typeof options === "string") {
      hint.textContent =
        options === "loading"
          ? "Loading configured models…"
          : "The model catalog is unavailable. You can still use Local guide.";
      return;
    }
    if (engine.disabled) {
      hint.textContent = options.managed
        ? "Local guide uses no credits. Connect a provider in Models & harnesses to choose a model."
        : "Local guide uses no credits. No connected chat models are available.";
    } else {
      hint.textContent =
        "Connected models use subscription or API credits. Changing models clears the conversation.";
    }
  }

  function setOptions(next: Options) {
    if (engine.value) clearThread();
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
    section = chatView(view);
    const [label, suggestion] = sections[section];
    element("chat-context").textContent = label;
    button("suggestion").textContent = suggestion;
  }

  function configure(show: boolean) {
    configuration.hidden = !show;
    conversation.hidden = show;
    settings.setAttribute("aria-expanded", String(show));
    if (panel.hidden) return;
    if (show) (engine.disabled ? element("chat-manage") : engine).focus();
    else {
      showLatest();
      composer.focus({ preventScroll: true });
    }
  }

  function setExpanded(expanded: boolean) {
    panel.hidden = !expanded;
    open.setAttribute("aria-expanded", String(expanded));
    open.setAttribute("aria-label", expanded ? "Hide chat" : "Open chat");
    configure(false);
  }

  function minimize() {
    cancel();
    setExpanded(false);
    if (signedIn()) open.focus({ preventScroll: true });
  }

  function reset() {
    setExpanded(false);
    clearThread();
    setOptions("unavailable");
  }

  open.addEventListener("click", () => {
    if (!signedIn()) return;
    if (!panel.hidden) return minimize();
    setExpanded(true);
    if (draft === empty) loadOptions();
    modelLabel();
  });
  settings.addEventListener("click", () => {
    if (signedIn()) configure(configuration.hidden === true);
  });
  pickModel.addEventListener("click", () => {
    if (signedIn()) configure(true);
  });
  button("done").addEventListener("click", () => configure(false));
  button("minimize").addEventListener("click", minimize);
  button("close").addEventListener("click", () => {
    minimize();
    clearThread();
  });
  element("chat-manage").addEventListener("click", minimize);
  panel.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || event.isComposing) return;
    if (configuration.hidden) minimize();
    else configure(false);
  });
  engine.addEventListener("change", () => {
    if (!signedIn()) return;
    clearThread();
    modelLabel();
  });
  stop.addEventListener("click", () => {
    cancel();
    composer.focus({ preventScroll: true });
  });
  retryButton.addEventListener("click", () => {
    if (retry) submit(retry.text, retry);
  });
  confirmButton.addEventListener("click", () => {
    if (panel.hidden || !configuration.hidden || pending || !signedIn()) return;
    const navigate = confirmNavigation;
    confirmNavigation = undefined;
    syncControls();
    navigate?.();
  });

  function runTool(exchange: Exchange, request: Resolved, tool: Tool, confirmRoute = false) {
    if (tool === "options" && typeof options === "string") return false;
    const effect = dispatch(draft, request, tool);
    if (!effect) return false;
    if (effect.kind === "navigate") {
      const [label] = sections[chatView(parseRoute(effect.hash).view)];
      const currentHash = window.location.hash;
      const navigate = () => {
        if (window.location.hash !== currentHash) return;
        window.location.hash = effect.hash;
        append(exchange, "tool-call", "Tool call", "Open " + label);
        append(exchange, "tool-result", "Tool result", "Opened " + label + ".");
      };
      if (confirmRoute) {
        confirmButton.textContent = "Open " + label;
        confirmNavigation = navigate;
      } else {
        navigate();
      }
    } else {
      if (tool === "choose") showSelection();
      const subject = request.intent.slice(request.intent.indexOf("_") + 1);
      const action =
        tool === "help" ? "Look up guide for " : tool === "choose" ? "Choose " : "List ";
      append(exchange, "tool-call", "Tool call", action + subject);
      append(exchange, "tool-result", "Tool result", effect.detail ?? chatGuide[request.intent]);
    }
    return true;
  }

  function guide(text: string) {
    const request = resolveChat(text, draft.choices(), section);
    if (!request) {
      message(
        "chat-feedback",
        "Try “What can I do here?” or choose a chat model for open conversation.",
        "error",
      );
      return;
    }
    const tool = chatTool(request.intent);
    if (tool === "options" && typeof options === "string") {
      message(
        "chat-feedback",
        options === "loading"
          ? "Loading options. Try again in a moment."
          : "The catalog is unavailable. Refresh Models & harnesses.",
      );
      return;
    }
    composer.value = "";
    composer.focus({ preventScroll: true });
    message("chat-feedback", "");
    const exchange = startExchange(text);
    if (tool === "help") append(exchange, "from-guide", "Local guide", chatGuide[request.intent]);
    else if (tool !== "reply") runTool(exchange, request, tool);
  }

  async function sendToModel(model: Model, text: string, previous?: Exchange) {
    const error = messageError(text);
    if (error) {
      message("chat-feedback", error, "error");
      return;
    }
    const command = withChatHistory(
      {
        request_id: crypto.randomUUID(),
        provider: model.provider,
        model: model.model,
        message: text,
        view: section,
      },
      history,
    );
    if (!command) {
      message("chat-feedback", "Shorten this message to fit the 16 KiB request limit.", "error");
      return;
    }
    const exchange = previous ?? startExchange(text);
    if (!previous) composer.value = "";
    composer.focus({ preventScroll: true });
    retry = undefined;
    confirmNavigation = undefined;
    const controller = new AbortController();
    const attempt = { controller, exchange };
    pending = attempt;
    const current = () => pending === attempt && signedIn();
    syncControls();
    message("chat-feedback", "Thinking…");
    showLatest();
    try {
      const result = await ask(command, controller.signal);
      if (!current()) return;
      if (!result?.data) {
        const failure = result?.error;
        if (
          !failure ||
          !("provider_status" in failure) ||
          failure.retry_after_seconds !== undefined
        )
          retry = exchange;
        message("chat-feedback", result ? chatError(result) : "No reply received.", "error");
        return;
      }
      const reply = result.data;
      let feedback = "";
      if (reply.tool !== "reply") {
        const choices = draft.choices();
        const request = modelToolRequest(reply, text, choices);
        const confirmRoute =
          reply.tool === "navigate" &&
          resolveChat(text, choices, section)?.intent !== request?.intent;
        if (!request || !runTool(exchange, request, reply.tool, confirmRoute)) {
          feedback =
            reply.tool === "choose"
              ? "The suggested change was skipped. Ask for one available option by name."
              : "The suggested action was skipped.";
        }
      }
      history = rememberChat(history, text, reply.text);
      append(exchange, "from-model", model.label, reply.text);
      if (feedback) append(exchange, "from-console", "Console", feedback);
      message("chat-feedback", "");
    } catch {
      if (current()) {
        retry = exchange;
        message(
          "chat-feedback",
          "Couldn’t load the reply. Try again or choose Local guide.",
          "error",
        );
      }
    } finally {
      if (current()) {
        pending = undefined;
        syncControls();
      }
    }
  }

  function submit(text: string, previous?: Exchange) {
    if (panel.hidden || !configuration.hidden || pending || !signedIn() || !text.trim()) return;
    const model = draft.engine(engine.value);
    if (model) void sendToModel(model, text, previous);
    else if (!engine.value) guide(text);
  }

  composer.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    event.preventDefault();
    chatForm.requestSubmit();
  });
  chatForm.addEventListener("submit", (event) => {
    event.preventDefault();
    submit(composer.value);
  });
  for (const example of examples)
    example.addEventListener("click", () => submit(example.textContent ?? ""));
  syncControls();
  return { visit, reset, setOptions, cancel, isOpen: () => !panel.hidden };
}
