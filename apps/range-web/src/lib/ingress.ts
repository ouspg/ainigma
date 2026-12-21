import type { components } from "@ainigma/range-client";
import { count, limitTime } from "./format.ts";

export function ingressDescription(task: components["schemas"]["VersionedTask"]) {
  const limits: string[] = [];
  if (task.max_concurrent_sessions !== null)
    limits.push(
      count(task.max_concurrent_sessions) +
        (task.max_concurrent_sessions === 1 ? " concurrent session" : " concurrent sessions"),
    );
  if (task.bucket_capacity !== null) limits.push(count(task.bucket_capacity) + " burst requests");
  if (task.refill_tokens !== null && task.refill_period_seconds !== null)
    limits.push(
      count(task.refill_tokens) + " requests per " + limitTime(task.refill_period_seconds),
    );
  if (task.rolling_hour_limit !== null)
    limits.push(count(task.rolling_hour_limit) + " requests per hour");
  const state =
    task.rate_limit_enabled === true
      ? "Rate limits enabled"
      : task.rate_limit_enabled === false
        ? "Rate limits disabled" + (limits.length ? " (configured values inactive)" : "")
        : "Rate limit status unknown";
  return [state, ...limits].join(" · ");
}
