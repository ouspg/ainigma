import guide from "./chat-guide.json" with { type: "json" };
import type { components } from "./api.generated.ts";

export type ChatIntent = components["schemas"]["ChatIntent"];
export type ChatView = components["schemas"]["ChatView"];

export const chatViewHelp = {
  overview: "help_overview",
  evaluations: "help_evaluations",
  catalog: "help_catalog",
  publish: "help_releases",
  agents: "help_agents",
  run: "help_run",
  standings: "help_standings",
} as const satisfies Record<ChatView, Extract<ChatIntent, `help_${string}`>>;

export function isChatView(value: unknown): value is ChatView {
  return typeof value === "string" && Object.hasOwn(chatViewHelp, value);
}

// Static reference material shared by the local guide and all model adapters.
// Never add names from operator state, protected responses, or chat messages.
export const chatGuide = guide satisfies Record<ChatIntent, string>;

export function isChatIntent(value: unknown): value is ChatIntent {
  return typeof value === "string" && Object.hasOwn(chatGuide, value);
}

export function chatTool(intent: ChatIntent): components["schemas"]["ChatTool"] {
  if (intent.startsWith("help_")) return "help";
  if (intent.startsWith("options_")) return "options";
  if (intent.startsWith("choose_")) return "choose";
  if (intent.startsWith("navigate_")) return "navigate";
  throw new Error("Unrecognized chat tool");
}
