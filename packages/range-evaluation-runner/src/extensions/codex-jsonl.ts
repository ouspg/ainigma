import { open, readdir, stat } from "node:fs/promises";
import { join } from "node:path";
import { z } from "zod";
import type {
  HarnessExtension,
  HarnessExtensionContext,
  HarnessExtensionHandle,
} from "../adapter.ts";
import { usageSchema, type Usage } from "../lifecycle.ts";

const maxReadBytes = 8 * 1024 * 1024;

const count = z.int().nonnegative();
const codexUsage = z
  .object({
    input_tokens: count,
    cached_input_tokens: count.optional(),
    cache_write_input_tokens: count.optional(),
    output_tokens: count,
    reasoning_output_tokens: count.optional(),
  })
  .passthrough();

const maxPendingLine = 1024 * 1024;
const maxFiles = 1024;
const maxDepth = 8;

export interface CodexJsonlExtensionOptions {
  /** Directory to scan recursively for `*.jsonl` files (usually an isolated CODEX_HOME). */
  readonly directory: string;
  readonly pollMs?: number;
}

type FileState = { offset: number; pending: string };

function toUsage(value: unknown): Usage | null {
  const parsed = codexUsage.safeParse(value);
  if (!parsed.success) return null;
  const usage = parsed.data;
  const result = usageSchema.safeParse({
    input_tokens: usage.input_tokens,
    ...(usage.cached_input_tokens === undefined
      ? {}
      : { cache_read_tokens: usage.cached_input_tokens }),
    ...(usage.cache_write_input_tokens === undefined
      ? {}
      : { cache_write_tokens: usage.cache_write_input_tokens }),
    output_tokens: usage.output_tokens,
    ...(usage.reasoning_output_tokens === undefined
      ? {}
      : { reasoning_tokens: usage.reasoning_output_tokens }),
  });
  return result.success ? result.data : null;
}

/**
 * Extract one normalized observation from a Codex JSONL line, if present.
 * Supports both the non-interactive `turn.completed` stream and persisted
 * rollout `event_msg.token_count` records. Content fields are never retained.
 */
export function parseCodexJsonlLine(line: string): Usage | null | "invalid" {
  let value: unknown;
  try {
    value = JSON.parse(line);
  } catch {
    return "invalid";
  }
  if (!value || typeof value !== "object") return "invalid";
  const record = value as Record<string, unknown>;
  if (record["type"] === "turn.completed") {
    const usage = toUsage(record["usage"]);
    return usage ?? "invalid";
  }
  if (record["type"] === "event_msg") {
    const payload = record["payload"];
    if (!payload || typeof payload !== "object") return null;
    const event = payload as Record<string, unknown>;
    if (event["type"] !== "token_count") return null;
    const info = event["info"];
    if (info === null) return null;
    if (!info || typeof info !== "object") return "invalid";
    // `last_token_usage` is the incremental observation for one model
    // request. `total_token_usage` is cumulative and must not be summed.
    const usage = toUsage((info as Record<string, unknown>)["last_token_usage"]);
    return usage ?? "invalid";
  }
  return null;
}

async function listJsonl(directory: string) {
  const files: string[] = [];
  async function walk(path: string, depth: number) {
    if (depth > maxDepth || files.length >= maxFiles) return;
    let entries;
    try {
      entries = await readdir(path, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (files.length >= maxFiles) return;
      if (entry.isSymbolicLink()) continue;
      const child = join(path, entry.name);
      if (entry.isDirectory()) await walk(child, depth + 1);
      else if (entry.isFile() && entry.name.endsWith(".jsonl")) files.push(child);
    }
  }
  try {
    const root = await stat(directory);
    if (root.isDirectory()) await walk(directory, 0);
  } catch {
    // The harness may create its home/sessions directory after the extension starts.
  }
  return files;
}

/**
 * Harness-specific Codex telemetry adapter. It tails isolated rollout files or
 * non-interactive JSONL output and emits only normalized usage observations.
 */
export function createCodexJsonlExtension(options: CodexJsonlExtensionOptions): HarnessExtension {
  const pollMs = options.pollMs ?? 100;
  return {
    id: "codex-jsonl",
    async start(context: HarnessExtensionContext): Promise<HarnessExtensionHandle> {
      const files = new Map<string, FileState>();
      let timer: NodeJS.Timeout | undefined;
      let stopped = false;
      let scanning = false;
      let invalid = false;
      let chain: Promise<void> = Promise.resolve();

      const markInvalid = () => {
        if (invalid) return;
        invalid = true;
        context.telemetry.invalidateUsage();
      };

      const processLine = (line: string) => {
        if (!line.trim() || invalid) return;
        const usage = parseCodexJsonlLine(line);
        if (usage === "invalid") {
          markInvalid();
        } else if (usage !== null) {
          context.telemetry.usage(usage);
        }
      };

      const scan = async () => {
        if (scanning) return;
        scanning = true;
        try {
          const paths = await listJsonl(options.directory);
          for (const path of paths) {
            let file = files.get(path);
            if (!file) {
              file = { offset: 0, pending: "" };
              files.set(path, file);
            }
            let handle;
            try {
              handle = await open(path, "r");
            } catch {
              continue;
            }
            try {
              const info = await handle.stat();
              if (info.size < file.offset) {
                file.offset = 0;
                file.pending = "";
              }
              if (info.size > file.offset) {
                const length = Math.min(info.size - file.offset, maxReadBytes);
                const buffer = Buffer.alloc(length);
                const { bytesRead } = await handle.read(buffer, 0, length, file.offset);
                file.offset += bytesRead;
                file.pending += buffer.subarray(0, bytesRead).toString("utf8");
                if (file.pending.length > maxPendingLine) {
                  markInvalid();
                  file.pending = "";
                  continue;
                }
                for (;;) {
                  const end = file.pending.indexOf("\n");
                  if (end < 0) break;
                  const line = file.pending.slice(0, end);
                  file.pending = file.pending.slice(end + 1);
                  processLine(line);
                }
              }
            } catch {
              markInvalid();
            } finally {
              await handle.close().catch(() => undefined);
            }
          }
        } catch {
          markInvalid();
        } finally {
          scanning = false;
        }
      };

      const schedule = () => {
        chain = chain.then(() => (stopped ? undefined : scan())).catch(() => undefined);
      };

      await scan();
      timer = setInterval(schedule, pollMs);
      timer.unref?.();

      return {
        async stop() {
          stopped = true;
          if (timer) {
            clearInterval(timer);
            timer = undefined;
          }
          await chain;
          await scan();
        },
      };
    },
  };
}
