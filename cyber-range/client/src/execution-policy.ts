import rawPolicy from "./execution-policy.json" with { type: "json" };
import type { components } from "./api.generated.ts";

export type ExecutionPolicyConfig = typeof rawPolicy;
export type ExecutionPolicy = components["schemas"]["ExecutionPolicy"];

const MAX_U32 = 0xffff_ffff;

function positiveU32(value: number, name: string): number {
  if (!Number.isInteger(value) || value < 1 || value > MAX_U32) {
    throw new RangeError(`Invalid execution policy limit: ${name}`);
  }
  return value;
}

function checkedAdd(left: number, right: number, name: string): number {
  const sum = left + right;
  if (sum > MAX_U32) {
    throw new RangeError(`Derived execution policy limit overflowed: ${name}`);
  }
  return sum;
}

/**
 * Derive outer HTTP deadlines from inner budgets plus positive overheads so
 * strict nesting holds by construction. Matches `crates/ainigma-range-api/src/policy.rs`.
 */
export function resolveExecutionPolicy(
  config: Readonly<ExecutionPolicyConfig>,
): Readonly<ExecutionPolicy> {
  const { range_provider_handler_overhead_seconds, range_request_overhead_seconds, ...rest } =
    config;
  const connect = positiveU32(rest.provider_connect_seconds, "provider_connect_seconds");
  const compatible = positiveU32(rest.compatible_request_seconds, "compatible_request_seconds");
  const chatgptModels = positiveU32(rest.chatgpt_models_seconds, "chatgpt_models_seconds");
  const chatgptTurn = positiveU32(rest.chatgpt_turn_seconds, "chatgpt_turn_seconds");
  const handler = positiveU32(rest.range_handler_seconds, "range_handler_seconds");
  const providerOverhead = positiveU32(
    range_provider_handler_overhead_seconds,
    "range_provider_handler_overhead_seconds",
  );
  const requestOverhead = positiveU32(
    range_request_overhead_seconds,
    "range_request_overhead_seconds",
  );

  if (connect >= compatible || connect >= chatgptModels || connect >= chatgptTurn) {
    throw new RangeError("Provider connect timeout must be shorter than provider request timeouts");
  }

  const range_provider_handler_seconds = checkedAdd(
    compatible,
    providerOverhead,
    "range_provider_handler_seconds",
  );
  const range_request_seconds = checkedAdd(
    Math.max(handler, range_provider_handler_seconds),
    requestOverhead,
    "range_request_seconds",
  );

  return Object.freeze({
    ...rest,
    range_provider_handler_seconds,
    range_request_seconds,
  });
}

export const executionPolicy: Readonly<ExecutionPolicy> = resolveExecutionPolicy(rawPolicy);
