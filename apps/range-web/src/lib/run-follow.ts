type RefreshResult = "continue" | "retry" | "stop";

const refreshIntervalMs = 3_000;
const retryIntervalMs = 15_000;

export const followingMessage = "Live updates every three seconds while this tab is visible.";
export const retryingMessage = "Live updates paused. Retrying in 15 seconds.";

export function followRun(
  signal: AbortSignal,
  visible: () => boolean,
  refresh: () => Promise<RefreshResult>,
  initialResult: Exclude<RefreshResult, "stop"> = "continue",
) {
  if (signal.aborted) return;
  let timer: ReturnType<typeof setTimeout>;
  const stop = () => clearTimeout(timer);
  const schedule = (delay: number) => {
    timer = setTimeout(() => void tick(), delay);
  };
  async function tick() {
    if (signal.aborted) return;
    if (!visible()) {
      schedule(refreshIntervalMs);
      return;
    }
    const result = await refresh();
    if (signal.aborted || result === "stop") {
      signal.removeEventListener("abort", stop);
      return;
    }
    schedule(result === "retry" ? retryIntervalMs : refreshIntervalMs);
  }
  signal.addEventListener("abort", stop, { once: true });
  schedule(initialResult === "retry" ? retryIntervalMs : refreshIntervalMs);
}
