import { chatTool, isChatIntent, type components } from "@ainigma/range-client";
import { isChoiceIntent, resolveChat, type ChatChoices, type Resolved } from "./chat-intents.ts";

type Api = components["schemas"];
type Command = Api["ChatCommand"];
type ModelMessage = Required<
  Pick<Command, "request_id" | "provider" | "model" | "view" | "message">
>;
export type ChatPair = NonNullable<Command["history"]>[number];

export const chatMessageLimit = 4096;
const replyLimit = 1800;
const historyLimit = 4;
const requestLimit = 16 * 1024;
const utf8 = new TextEncoder();

export function messageError(text: string) {
  if (!text.isWellFormed()) return "Remove invalid Unicode characters and try again.";
  let length = 0;
  for (const char of text) {
    length += 1;
    if (length > chatMessageLimit)
      return `Messages can contain up to ${chatMessageLimit} characters.`;
    // The range API counts Unicode code points and permits tabs and newlines.
    const point = char.charCodeAt(0);
    if ((point < 32 && char !== "\t" && char !== "\n") || (point >= 127 && point <= 159))
      return "Remove unsupported control characters and try again.";
  }
  return "";
}

export function withChatHistory(
  { request_id, provider, model, message, view }: ModelMessage,
  previous: readonly ChatPair[],
): Command | undefined {
  const history = previous.slice(-historyLimit).map(({ user, assistant }) => ({ user, assistant }));
  const body = { request_id, provider, model, message, view, history };
  while (utf8.encode(JSON.stringify(body)).length > requestLimit) {
    if (!history.length) return undefined;
    history.shift();
  }
  return body;
}

export function rememberChat(
  previous: readonly ChatPair[],
  user: string,
  reply: string,
): ChatPair[] {
  const assistant = Array.from(reply).slice(0, replyLimit).join("");
  return [...previous, { user, assistant }].slice(-historyLimit);
}

export function modelToolRequest(
  { intent, tool }: Api["ChatResult"],
  currentMessage: string,
  choices: ChatChoices,
): Resolved | undefined {
  if (!isChatIntent(intent) || chatTool(intent) !== tool) return;
  if (!isChoiceIntent(intent)) return { intent };
  // Only the current message can authorize a draft change. Resolve against live choices.
  const request = resolveChat(currentMessage, choices);
  return request?.intent === intent ? request : undefined;
}
