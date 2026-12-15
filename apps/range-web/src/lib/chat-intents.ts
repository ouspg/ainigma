import {
  chatGuide,
  chatViewHelp,
  isChatIntent,
  type ChatIntent,
  type ChatView,
} from "@ainigma/range-client";

export const intents = Object.keys(chatGuide).filter(isChatIntent);

export type ChatOption = {
  readonly ref: string;
  readonly label: string;
  readonly aliases: readonly string[];
};

const fields = ["model", "harness", "effort"] as const;
type Field = (typeof fields)[number];

export type ChatChoices = Readonly<Record<Field, readonly ChatOption[]>>;
type ChooseIntent = Extract<ChatIntent, `choose_${Field}`>;
type DirectIntent = Exclude<ChatIntent, ChooseIntent>;

export type Resolved = { intent: DirectIntent } | { intent: ChooseIntent; ref: string };

export function isChoiceIntent(intent: ChatIntent): intent is ChooseIntent {
  return intent === "choose_model" || intent === "choose_harness" || intent === "choose_effort";
}

function optionsRequest(names: string, field: string): RegExp {
  return new RegExp(
    `^(?:(?:list|show(?: me)?) (?:the |my |available )?${names}|` +
      `(?:what|which) ${names} (?:can i use|are available)|` +
      `(?:list|show(?: me)?|what are) (?:the |my )?(?:${field} options|options for (?:${field}|${names})))$`,
  );
}

function navigationRequest(view: string): RegExp {
  return new RegExp(
    `^(?:(?:open|go to|navigate to|show(?: me)?|take me to) (?:the )?)?${view}(?: page)?$`,
  );
}

function guidanceRequest(topic: string, actions: string): RegExp {
  return new RegExp(
    `^(?:(?:explain|help with|how do i use) (?:the )?(?:${topic})(?: page)?|` +
      `(?:how|where) (?:do|can) i (?:${actions}))$`,
  );
}

const contextualHelp =
  /^(?:help|what can (?:i|you) do here|what is this page|explain this page|how do i use this page|what should i do next)$/;

const directRequests = {
  help_navigation:
    /^(?:help (?:me )?(?:navigate|with navigation)|explain navigation|what can (?:i|you) do|how do i (?:navigate|use (?:this|the) console))$/,
  help_overview: guidanceRequest("scoreboard|overview|getting started", "get started|start"),
  help_catalog: guidanceRequest(
    "catalog|models (?:&|and) harnesses",
    "(?:browse|view|refresh) (?:the )?catalog|(?:find|browse) (?:available )?(?:models|harnesses|models (?:&|and) harnesses)",
  ),
  help_evaluations: guidanceRequest(
    "evaluations",
    "(?:start|assign|configure|repeat) (?:a|an|the) (?:run|evaluation)",
  ),
  help_releases: guidanceRequest(
    "releases|release history",
    "publish (?:a|the) release|(?:see|view) (?:the )?release history",
  ),
  help_agents: guidanceRequest(
    "agents(?: (?:&|and) keys)?|(?:agent )?keys|key history",
    "(?:find|register|disable) an agent|manage (?:agent )?(?:access|keys)|(?:issue|rotate|revoke) (?:an?|the) (?:agent )?key|(?:see|review) (?:the )?key history",
  ),
  help_run: guidanceRequest(
    "run details?",
    "(?:find|look up|load|inspect|refresh|cancel) (?:a|the|my) run(?: by (?:its )?id)?|(?:review|see) (?:the )?run (?:score|measurements|outcome)",
  ),
  help_standings: guidanceRequest(
    "standings|run comparisons?|benchmarks?",
    "(?:compare|benchmark) (?:two |ranked |selected )?runs|(?:find|see|view|load) (?:the )?(?:release )?standings",
  ),
  help_models:
    /^(?:(?:explain|help with) models|what (?:is (?:a|the) model|are models)|how (?:do|can) i (?:change|choose|select|switch) (?:the |my )?chat model)$/,
  help_harnesses:
    /^(?:(?:explain|help with) harnesses|what (?:is (?:a|the) harness|are harnesses))$/,
  help_effort:
    /^(?:(?:explain|help with|what is) (?:the )?(?:(?:reasoning )?effort|thinking level)|what does (?:(?:reasoning )?effort|thinking level) mean)$/,
  help_usage: /^(?:(?:explain|help with|what (?:is|are)) (?:the )?(?:token )?usage(?: counters)?)$/,
  help_cache:
    /^(?:(?:explain|help with|what (?:is|are)) (?:a |the )?(?:prompt )?cach(?:e(?: hits?| hit rate| reads?| writes?)?|ing)|what does (?:a )?cache hit mean)$/,
  help_connect:
    /^(?:(?:how (?:do|can) i|help me) connect (?:(?:a|my|the) (?:model|provider|(?:(?:provider|chatgpt) )?subscription|chatgpt account)|chatgpt)|explain (?:how to connect|subscription connections))$/,
  options_models: optionsRequest("models", "model"),
  options_harnesses: optionsRequest("harnesses", "harness"),
  options_efforts: optionsRequest(
    "(?:(?:reasoning )?efforts|thinking levels)",
    "(?:(?:reasoning )?effort|thinking level)",
  ),
  navigate_catalog: navigationRequest("(?:catalog|models (?:&|and) harnesses)"),
  navigate_overview: navigationRequest("(?:scoreboard|overview)"),
  navigate_evaluations: navigationRequest("evaluations"),
  navigate_releases: navigationRequest("releases"),
  navigate_agents: navigationRequest("agents(?: (?:&|and) keys)?"),
  navigate_run: navigationRequest("run details?"),
  navigate_standings: navigationRequest("standings"),
} satisfies Record<DirectIntent, RegExp>;

const fieldIntents = {
  model: "choose_model",
  harness: "choose_harness",
  effort: "choose_effort",
} as const satisfies { [F in Field]: `choose_${F}` };

const choiceRequest =
  /^(?:(?:show(?: me)?|list) (?:the )?models,? and )?(?:choose|select|use|set|change|switch to) (.+)$/;
const fieldBeforeChoice = /^(model|harness|(?:reasoning )?effort|thinking level) (?:to )?(.+)$/;
const fieldAfterChoice = /^(.+?) (model|harness|(?:reasoning )?effort|thinking level)$/;

function normalize(text: string): string {
  return text.toLowerCase().trim().replace(/ +/g, " ");
}

export function resolveChat(
  input: string,
  choices: ChatChoices,
  view?: ChatView,
): Resolved | undefined {
  if (input.length > 256 || /[^a-zA-Z0-9 ,+._()&!?/-]/.test(input)) return undefined;

  const prompt = normalize(input).replace(
    /^(?:please,? )?(?:(?:can|could|would) you (?:please )?)?/,
    "",
  );
  const withoutPunctuation = prompt.replace(/ ?[.!?]$/, "");
  // Keep the full form because punctuation or a trailing "please" may be part of a catalog label.
  const commands = [
    ...new Set([prompt, withoutPunctuation, withoutPunctuation.replace(/,? please$/, "")]),
  ];

  let resolved: Resolved | undefined = commands.some((command) => contextualHelp.test(command))
    ? { intent: view === undefined ? "help_navigation" : chatViewHelp[view] }
    : undefined;
  for (const intent of intents) {
    if (isChoiceIntent(intent)) continue;
    if (!commands.some((command) => directRequests[intent].test(command))) continue;
    if (resolved) return undefined;
    resolved = { intent };
  }

  const names: Record<Field, Set<string>> = {
    model: new Set(),
    harness: new Set(),
    effort: new Set(),
  };
  for (const command of commands) {
    const choice = choiceRequest.exec(command)?.[1];
    if (!choice) continue;
    const name = choice.replace(/^the /, "");
    const before = fieldBeforeChoice.exec(name);
    const after = fieldAfterChoice.exec(name);
    const qualifier = (before?.[1] ?? after?.[2])?.replace(
      /^(?:reasoning effort|thinking level)$/,
      "effort",
    );
    const value = before?.[2] ?? after?.[1];
    for (const field of fields) {
      if (qualifier && qualifier !== field) continue;
      names[field].add(choice);
      names[field].add(name);
      if (value) {
        names[field].add(value);
        names[field].add(value.replace(/^the /, ""));
      }
    }
  }

  for (const field of fields) {
    if (!names[field].size) continue;
    for (const { ref, label, aliases } of choices[field]) {
      if (
        !names[field].has(normalize(label)) &&
        !aliases.some((alias) => names[field].has(normalize(alias)))
      )
        continue;
      if (resolved) return undefined;
      resolved = { intent: fieldIntents[field], ref };
    }
  }
  return resolved;
}
