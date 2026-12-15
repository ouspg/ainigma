import {
  chatGuide,
  chatTool,
  chatViewHelp,
  isChatIntent,
  isChatView,
  type components,
} from "@ainigma/range-client";
import { z } from "zod";
import { catalogId, ProviderLimit } from "./model.ts";
import { select } from "./providers.ts";

type Api = components["schemas"];
const command = z.strictObject({
  request_id: z.guid().lowercase(),
  provider: catalogId,
  model: catalogId,
  intent: z.custom<Api["ChatIntent"]>(isChatIntent),
  view: z.custom<Api["ChatView"]>(isChatView).exactOptional(),
}) satisfies z.ZodType<Api["ChatCommand"]>;
const maxReplyScalars = 1800;
const text = z
  .string()
  .min(1)
  // Match JSON Schema and the API's count of Unicode scalars, including astral characters.
  .refine(
    (value) =>
      value.isWellFormed() && value.trim() !== "" && Array.from(value).length <= maxReplyScalars,
  )
  .refine((value) => !/\p{Cc}/u.test(value.replaceAll(/[\n\t]/g, "")))
  .meta({ maxLength: maxReplyScalars });

// The section selects static guidance. No page data, identifiers or history enter the prompt.
function prompt(intent: Api["ChatIntent"], tool: Api["ChatTool"], view?: Api["ChatView"]) {
  const lines = [
    "You help operators use the Ainigma Range console. Reply conversationally in one or two short sentences of plain text using only this guidance.",
    "Request the named UI tool. The console owns all arguments, lists choices and reports the outcome after your reply. Never invent options, claim to see live data or claim an action has already happened.",
    `Intent: ${intent}`,
    `Tool: ${tool}`,
  ];
  const section = view && chatViewHelp[view];
  if (section) lines.push(`Current section guidance: ${chatGuide[section]}`);
  if (section !== intent) lines.push(chatGuide[intent]);
  return lines.join("\n");
}

export function createChat() {
  let active: AbortController | undefined;
  const recent = new Map<string, number>();

  async function reply(line: string, catalog: Api["Catalog"] | undefined, parent: AbortSignal) {
    const request = command.parse(JSON.parse(line));
    // The Rust peer emits canonical JSON. Reject duplicates, extra frames and escapes.
    if (JSON.stringify(request) + "\n" !== line) return "error";
    const { request_id, provider, model, intent, view } = request;

    // One owner per host. A rolling 12/minute limit bounds the ten-minute
    // replay window to 120 entries, including failed and cancelled turns.
    const now = performance.now();
    let count = 0;
    for (const [id, at] of recent) {
      if (now - at >= 600_000) recent.delete(id);
      if (now - at < 60_000) count++;
    }
    if (recent.has(request_id)) return "error";
    if (count >= 12) return "limited";
    recent.set(request_id, now);
    if (active) return "limited";
    const direct = select(catalog, provider, model);
    if (!direct) return "error";

    const tool = chatTool(intent);
    const schema = z.strictObject({ text, tool: z.literal(tool) }) satisfies z.ZodType<
      Api["ChatResult"]
    >;
    active = new AbortController();
    const signal = AbortSignal.any([parent, active.signal, AbortSignal.timeout(12_000)]);
    try {
      signal.throwIfAborted();
      const response = await direct(schema).infer(prompt(intent, tool, view), signal);
      signal.throwIfAborted();
      return JSON.stringify(schema.parse(JSON.parse(response.text)));
    } catch (error) {
      return !signal.aborted && error instanceof ProviderLimit ? "limited" : "error";
    } finally {
      active = undefined;
    }
  }

  return { reply, cancel: () => active?.abort() };
}
