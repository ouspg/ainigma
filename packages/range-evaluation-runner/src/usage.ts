import { usageSchema, type Usage } from "./lifecycle.ts";

export type UsageKey = keyof Usage;

/**
 * Sums observations from one primary telemetry source. A counter is known only
 * when every observation in the run measured it. Calling `invalidate` drops all
 * totals so an incomplete or ambiguous source is reported as unknown.
 */
export class UsageAccumulator {
  private readonly totals = new Map<UsageKey, number | undefined>();
  private started = false;
  private invalidated = false;

  add(usage: Usage) {
    if (this.invalidated) return;
    const parsed = usageSchema.parse(usage);
    for (const key of usageSchema.unwrap().keyType.options as readonly UsageKey[]) {
      const value = parsed[key];
      if (!this.started) {
        if (value !== undefined) this.totals.set(key, value);
        else this.totals.set(key, undefined);
      } else if (this.totals.get(key) !== undefined && value !== undefined) {
        const next = (this.totals.get(key) ?? 0) + value;
        this.totals.set(key, Number.isSafeInteger(next) ? next : undefined);
      } else {
        this.totals.set(key, undefined);
      }
    }
    this.started = true;
  }

  invalidate() {
    this.invalidated = true;
    this.totals.clear();
  }

  snapshot() {
    if (this.invalidated) return usageSchema.parse({});
    const result: Partial<Record<UsageKey, number>> = {};
    for (const [key, value] of this.totals) {
      if (value !== undefined) result[key] = value;
    }
    return usageSchema.parse(result);
  }
}
