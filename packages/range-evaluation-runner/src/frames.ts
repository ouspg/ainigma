import type { Readable, Writable } from "node:stream";
import { once } from "node:events";

// Private, bounded JSON Lines. Malformed input never becomes a diagnostic.
export async function* frames(source: Readable, limit = 32768): AsyncGenerator<unknown> {
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let pending = "";
  for await (const chunk of source) {
    if (!(chunk instanceof Uint8Array)) throw new Error("Invalid channel");
    pending += decoder.decode(chunk, { stream: true });
    while (pending.includes("\n")) {
      const index = pending.indexOf("\n");
      if (index > limit) throw new Error("Oversized message");
      const line = pending.slice(0, index);
      pending = pending.slice(index + 1);
      try {
        yield JSON.parse(line);
      } catch {
        throw new Error("Malformed message");
      }
    }
    if (pending.length > limit) throw new Error("Oversized message");
  }
  if (pending || decoder.decode()) throw new Error("Truncated message");
}

export async function readFrame(input: AsyncIterator<unknown>): Promise<unknown> {
  const message = await input.next();
  if (message.done) throw new Error("Disconnected");
  return message.value;
}

export async function sendFrame(
  stream: Writable,
  data: unknown,
  signal: AbortSignal,
  limit = 32768,
) {
  signal.throwIfAborted();
  const encoded = JSON.stringify(data);
  if (!encoded || encoded.length > limit) throw new Error("Invalid outgoing message");
  if (!stream.write(encoded + "\n")) await once(stream, "drain", { signal });
}
