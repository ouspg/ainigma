export type Route =
  | { view: "publish" | "catalog" }
  | { view: "scoreboard" | "evaluations" | "agents" | "run" | "standings"; id?: string };

export type View = Route["view"];

export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const evaluationLimitsRoute = "#evaluations/new/limits";

export function parseRoute(hash: string): Route {
  if (hash === "#catalog") return { view: "catalog" };
  if (hash === "#publish") return { view: "publish" };
  if (hash === "#evaluations") return { view: "evaluations" };
  if (hash === "#evaluations/new" || hash === evaluationLimitsRoute)
    return { view: "evaluations", id: "new" };
  if (hash === "#agents") return { view: "agents" };
  if (hash === "#run") return { view: "run" };
  if (hash === "#standings") return { view: "standings" };
  const match = /^#(scoreboard|evaluations|agents|run|standings)\/([a-f0-9-]+)$/i.exec(hash);
  const view = match?.[1];
  const id = match?.[2];
  if (
    (view === "scoreboard" ||
      view === "evaluations" ||
      view === "agents" ||
      view === "run" ||
      view === "standings") &&
    id &&
    uuid.test(id)
  ) {
    return { view, id: id.toLowerCase() };
  }
  return { view: "scoreboard" };
}

const integer = new Intl.NumberFormat();
const percentage = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });
const seconds = new Intl.NumberFormat(undefined, { maximumFractionDigits: 3 });
export const localDateTime = new Intl.DateTimeFormat(undefined, {
  dateStyle: "medium",
  timeStyle: "long",
});
const utcDateTime = new Intl.DateTimeFormat(undefined, {
  dateStyle: "medium",
  timeStyle: "medium",
  timeZone: "UTC",
});

export function count(value?: number | null): string {
  return value == null ? "Unknown" : integer.format(value);
}

export function hitRate(value?: number | null, inputTokens?: number | null): string {
  if (inputTokens === 0) return "Undefined (zero input)";
  if (value == null) return "Unknown";
  if (value > 0 && value < 0.01) return "<0.01%";
  return `${percentage.format(value)}%`;
}

export function timestamp(value?: string | null): string {
  return value == null ? "Unavailable" : `${utcDateTime.format(new Date(value))} UTC`;
}

export function providerLabel(provider: string) {
  return provider === "private" ? "Private provider" : provider;
}

export function duration(ms: number | null): string {
  if (ms === null) return "Unknown";
  if (ms < 1000) return `${count(ms)} ms`;
  const wholeMinutes = Math.floor(ms / 60_000);
  const remaining = seconds.format((ms % 60_000) / 1000);
  return wholeMinutes ? `${count(wholeMinutes)}m ${remaining}s` : `${remaining} s`;
}

export function limitTime(seconds: number) {
  return seconds % 60 === 0 ? count(seconds / 60) + " min" : duration(seconds * 1000);
}

export const runStatus = {
  running: "Running",
  completed: "Completed",
  cancelled: "Cancelled",
  expired: "Expired",
} as const;
