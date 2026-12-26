import type { components } from "./api.generated.ts";

type Api = components["schemas"];

// Only validated codes select messages. Never substitute provider-supplied text.
const explanations = {
  connection_failed:
    "Could not connect. Check the API base URL, DNS, network access and TLS certificate.",
  connection_lost:
    "The connection ended without a complete reply. Check whether the request finished before repeating it.",
  request_timeout: "The request timed out without a usable result.",
  invalid_response:
    "Range could not use the reply. Check the API base URL and OpenAI compatibility.",
  completion_truncated:
    "The reply reached the completion token limit. Reasoning and output share this budget. Increase the completion token limit or reduce reasoning effort.",
  content_filtered: "The provider’s content filter blocked the reply.",
  model_refusal: "The model refused to complete the request.",
  completion_error: "The provider reported an error while generating the reply.",
  invalid_tool_call:
    "The provider returned an invalid or unsupported tool call. Check the model’s tool support and the tool definitions.",
  too_many_tool_calls: "The model requested more than 32 tool calls in a single turn.",
  invalid_usage:
    "The provider returned invalid token usage. Check that the endpoint returns OpenAI-compatible usage counts.",
  empty_completion: "The model returned no usable text or tool calls.",
  catalog_too_large: "The model list exceeds Range’s 4 MiB discovery limit.",
  response_too_large: "The model reply exceeds Range’s 2 MiB limit. Reduce the output token limit.",
  too_many_models: "The provider listed more than 2,048 models. Use a smaller catalog.",
  redirect: "Range does not follow redirects. Enter the final API base URL directly.",
  bad_request: "The provider rejected the request. Check the request and model settings.",
  context_length_exceeded:
    "The request exceeds the model’s context limit. Shorten the input or reduce the requested output.",
  unsupported_parameter: "The model or endpoint does not support a request parameter.",
  unsupported_value: "The model or endpoint does not support a supplied parameter value.",
  invalid_value: "The provider rejected a parameter value. Check the request and model settings.",
  missing_required_parameter: "The provider requires a parameter that was not supplied.",
  invalid_service_tier: "Check which service tiers the project allows in the provider settings.",
  authentication_rejected:
    "Authentication failed. Check the API key, required headers, organization, project and IP restrictions.",
  invalid_api_key: "The provider rejected the API key as invalid. Check or replace the key.",
  access_denied:
    "Access denied. Check account permissions, regional availability and provider policies.",
  policy_violation:
    "The provider stopped this conversation for a policy violation. Do not resubmit it.",
  resource_not_found:
    "Resource not found. Check the API base URL, required path prefix and model ID.",
  model_not_found:
    "The model does not exist or this account cannot access it. Check the model ID and permissions.",
  request_conflict: "The request conflicts with the provider’s current state.",
  unprocessable_request:
    "The provider could not process the request. Check the input and model settings.",
  limit_reached: "A limit was reached. Check the provider’s rate limits, quota and billing.",
  rate_limit_exceeded: "Rate limit reached. Reduce the request or token rate.",
  slow_down: "The request rate increased too quickly. Reduce it and increase it gradually.",
  insufficient_quota: "Insufficient quota. Check the provider’s billing and usage limits.",
  credit_balance_exhausted:
    "The credit balance for this request is depleted. Confirm the billing account with its administrator.",
  organization_spend_limit_exceeded:
    "Organization spend limit reached. Ask the organization owner to review the limit.",
  project_spend_limit_exceeded:
    "Project spend limit reached. Review the project’s spending limit or wait for it to reset.",
  api_key_spend_limit_exceeded:
    "API key spend limit reached. Review the key’s spending limit or wait for it to reset.",
  organization_usage_limit_exceeded:
    "Organization usage limit reached. Contact the provider about the approved usage limit.",
  server_is_overloaded: "The model is temporarily overloaded.",
  server_error: "The provider reported a server error. Check its service status.",
  request_rejected:
    "The provider rejected the request. Check the API base URL and request settings.",
} satisfies Record<Api["ProviderError"], string>;

export function providerErrorMessage(
  failure: Api["ProviderFailure"],
  operation: "discovery" | "completion" = "completion",
) {
  const { error, provider_status: status, retry_after_seconds: wait } = failure;
  const source = status === null ? "Model provider" : `Model provider (HTTP ${status})`;
  let timeout: string | undefined;
  if (status === 408) timeout = "The provider reported that the request timed out.";
  else if (status === 504) timeout = "The gateway timed out waiting for an upstream response.";
  else if (error === "request_timeout") timeout = explanations[error];
  if (timeout) {
    const warning =
      operation === "completion"
        ? " Completion and billing are unknown. Check provider usage before repeating the request."
        : "";
    return `${source}: ${timeout}${warning}`;
  }

  const detail =
    operation === "discovery" && error === "resource_not_found"
      ? "Model list not found. Check the API base URL and any required prefix, such as /v1. Range appends /models."
      : explanations[error];
  const retry =
    wait === undefined
      ? ""
      : ` Wait at least ${wait} ${wait === 1 ? "second" : "seconds"} before retrying.`;
  return `${source}: ${detail}${retry}`;
}

/** Untrusted plain text for the operator who made the request. */
export function providerDiagnosticText(diagnostic: Api["ProviderDiagnostic"] | null | undefined) {
  if (!diagnostic) return "";
  const { message, code, type, param, field, expected, received } = diagnostic;
  const lines = [
    ["Message", message],
    ["Code", code],
    ["Type", type === code ? undefined : type],
    ["Parameter", param],
    ["Field", field === param ? undefined : field],
    ["Expected", expected],
    ["Received", received],
  ] as const;
  return lines
    .flatMap(([label, value]) => (value?.trim() ? [`${label} · ${value}`] : []))
    .join("\n");
}
