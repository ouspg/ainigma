import {
  ActivityHistory,
  conversationEntries,
  streamEventView,
  type ActivityEvent,
  type ActivityRowView,
  type HttpExchangeEvent,
  type StreamEvent,
  type StreamEventView,
} from "./run-trace.ts";

export type TraceCursor = { stream: number; telemetry: number };
export const beginning: TraceCursor = { stream: 0, telemetry: 0 };

type Page<T> = { events: readonly T[]; next_after?: number | null };

// A stream page may be short because it reached the byte budget. The API can
// also return next_after on the last page. Only an empty page proves EOF.
// Limit the work before painting again, including if the writer never stops.
export async function readBatch<T extends { sequence: number }>(
  after: number,
  until: number | undefined,
  fetch: (after: number) => Promise<Page<T> | undefined>,
) {
  const events: T[] = [];
  let size = 0;
  let more = false;
  for (let i = 0; i < 4; i++) {
    if (until !== undefined && after >= until) break;
    const page = await fetch(after);
    if (!page) return undefined;
    if (page.events.length > 100) throw new Error("Oversized trace page");
    if (page.next_after != null && page.next_after !== page.events.at(-1)?.sequence)
      throw new Error("Invalid trace cursor");
    for (const event of page.events) {
      if (!Number.isSafeInteger(event.sequence) || event.sequence <= after)
        throw new Error("Invalid trace sequence");
      after = event.sequence;
      if (until === undefined || after <= until) events.push(event);
    }
    more = page.events.length > 0 && (until === undefined || after < until);
    if (!more) break;
    // Keep a batch of large bodies small even when each response is valid.
    size += JSON.stringify(page.events).length;
    if (size >= 1_000_000) break;
  }
  return { events, more, size };
}

// Bound retained payloads as well as tiny records. At the boundary the reader
// offers an explicit section change. A poll can never evict a selected row.
const maxEvents = 25_000;
const maxCharacters = 24 * 1024 * 1024;

export class TraceHistory {
  readonly stream: StreamEvent[] = [];
  readonly telemetry: ActivityEvent[] = [];
  readonly #groups = new ActivityHistory();
  #characters = 0;
  #start: TraceCursor;
  conversation: readonly StreamEventView[] = [];
  activity: readonly ActivityRowView[] = [];

  constructor(start = beginning) {
    this.#start = start;
  }

  get cursor(): TraceCursor {
    return {
      stream: this.stream.at(-1)?.sequence ?? this.#start.stream,
      telemetry: this.telemetry.at(-1)?.sequence ?? this.#start.telemetry,
    };
  }

  get full() {
    return (
      this.stream.length + this.telemetry.length >= maxEvents || this.#characters >= maxCharacters
    );
  }

  append(stream: readonly StreamEvent[], telemetry: readonly ActivityEvent[], characters: number) {
    this.#characters += characters;
    this.stream.push(...stream);
    this.telemetry.push(...telemetry);
    const exchanges: HttpExchangeEvent[] = [];
    const messages: StreamEventView[] = [];
    for (const event of stream) {
      if (event.kind !== "http_exchange") messages.push(streamEventView(event));
      else if (event.http_exchange) {
        const { sequence, session_id, captured_at, http_exchange } = event;
        exchanges.push({ sequence, session_id, captured_at, http_exchange });
      }
    }
    if (messages.length) {
      // Only a message at the boundary can be continued by the new events.
      const last = this.conversation.at(-1);
      const merged = conversationEntries(last ? [last, ...messages] : messages);
      this.conversation = [...this.conversation.slice(0, -1), ...merged];
    }
    if (this.#groups.append(telemetry, exchanges)) this.activity = this.#groups.rows.slice();
  }
}
