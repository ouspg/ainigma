//! Provider-neutral tool-calling contract and protocol codecs.
//!
//! The runner exchanges canonical messages and MCP-shaped tool definitions
//! with the API. Each codec translates those types to one provider wire
//! protocol, including request encoding and response decoding/validation.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use utoipa::ToSchema;

use crate::{
    compatible::{ProviderError, ReplyError},
    error::Error,
};

pub(crate) const MAX_INFERENCE_MESSAGES: usize = 128;
pub(crate) const MAX_INFERENCE_TOOLS: usize = 16;
pub(crate) const MAX_TOOL_CALLS: usize = 32;
pub(crate) const MAX_MESSAGE_BYTES: usize = 32 * 1024;
pub(crate) const MAX_CONTENT_BYTES: usize = 32 * 1024;
pub(crate) const MAX_THINKING_BYTES: usize = 256 * 1024;
pub(crate) const MAX_REASONING_ITEMS: usize = 16;
pub(crate) const MAX_ENCRYPTED_REASONING_BYTES: usize = 256 * 1024;
pub(crate) const MAX_TOOL_SCHEMA_BYTES: usize = 8 * 1024;
pub(crate) const MAX_TOOL_ARGUMENT_BYTES: usize = 16 * 1024;
pub(crate) const MAX_TOOL_CALL_BYTES: usize = 64 * 1024;
pub(crate) const MAX_INFERENCE_BYTES: usize = 1024 * 1024;
pub(crate) const MAX_INFERENCE_BODY_BYTES: usize = 1280 * 1024;
pub(crate) const MAX_PROVIDER_COMPLETION_BYTES: usize = 2 * 1024 * 1024;
pub(crate) const MAX_PLAN_FRAME_BYTES: usize = 1536 * 1024;
pub(crate) const MAX_PLAN_OUTPUT_ITEMS: usize = MAX_TOOL_CALLS + 16;
pub(crate) const MAX_PLAN_MESSAGE_CONTENT_ITEMS: usize = 16;

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
pub enum ToolCallingMode {
    #[default]
    #[serde(rename = "openai_chat")]
    OpenAiChat,
}

impl ToolCallingMode {
    pub(crate) fn is_supported(self) -> bool {
        matches!(self, Self::OpenAiChat)
    }
}

/// MCP-style tool definitions exchanged with the runner over the private
/// inference endpoint. Codecs translate them to provider function tools.
#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct InferenceTool {
    #[schema(pattern = "^[a-z][a-z0-9_-]{0,63}$")]
    pub name: String,
    #[schema(max_length = 1024)]
    pub description: String,
    #[serde(rename = "inputSchema")]
    pub input_schema: Value,
}

/// One tool invocation: MCP-style name and object arguments plus a bounded
/// opaque call ID used to correlate the tool result.
#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct InferenceToolCall {
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    pub id: String,
    #[schema(pattern = "^[a-z][a-z0-9_-]{0,63}$")]
    pub name: String,
    #[serde(deserialize_with = "crate::model::object")]
    pub arguments: Value,
}

/// Opaque encrypted reasoning item returned by stateless Responses turns and
/// replayed verbatim on subsequent turns to preserve reasoning continuity.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct InferenceReasoningItem {
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(
        nullable = false,
        min_length = 1,
        max_length = 128,
        pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$"
    )]
    pub id: Option<String>,
    #[schema(min_length = 1, max_length = 262144)]
    pub encrypted_content: String,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum InferenceRole {
    System,
    User,
    Assistant,
    Tool,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct InferenceMessage {
    pub role: InferenceRole,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, max_length = 32768)]
    pub content: Option<String>,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, min_length = 1, max_length = 262144)]
    pub thinking: Option<String>,
    #[serde(
        default,
        deserialize_with = "crate::model::present_objects",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, min_items = 1, max_items = 16)]
    pub reasoning_items: Option<Vec<InferenceReasoningItem>>,
    #[serde(
        default,
        deserialize_with = "crate::model::present_objects",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, max_items = 32)]
    pub tool_calls: Option<Vec<InferenceToolCall>>,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(
        nullable = false,
        min_length = 1,
        max_length = 128,
        pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$"
    )]
    pub tool_call_id: Option<String>,
}

pub(crate) fn valid_tool_name(value: &str) -> bool {
    (1..=64).contains(&value.len())
        && value.as_bytes()[0].is_ascii_lowercase()
        && value
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"_-".contains(&b))
}

pub(crate) fn valid_tool_call_id(value: &str) -> bool {
    (1..=128).contains(&value.len())
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._:-".contains(&b))
}

pub(crate) fn valid_encrypted_reasoning(value: &str) -> bool {
    (1..=MAX_ENCRYPTED_REASONING_BYTES).contains(&value.len())
        && value.bytes().all(|b| b.is_ascii_graphic())
}

pub(crate) enum ReplyMode<'a> {
    Plain,
    Chat(&'a [InferenceTool]),
}

pub(crate) struct ToolChatReply {
    pub text: String,
    pub thinking: Option<String>,
    pub tool_calls: Option<Vec<InferenceToolCall>>,
}

pub(crate) trait ToolCallingCodec: Sync {
    fn encode_request(
        &self,
        request: &mut Value,
        messages: &[InferenceMessage],
        tools: &[InferenceTool],
    ) -> Result<(), Error>;

    fn decode_response(
        &self,
        reply: &Value,
        mode: ReplyMode<'_>,
        content_echo: &dyn Fn(&str) -> bool,
        token_echo: &dyn Fn(&str) -> bool,
    ) -> Result<ToolChatReply, ReplyError>;
}

static OPENAI_CHAT: OpenAiChatCodec = OpenAiChatCodec;

pub(crate) fn codec(mode: ToolCallingMode) -> Result<&'static dyn ToolCallingCodec, Error> {
    match mode {
        ToolCallingMode::OpenAiChat => Ok(&OPENAI_CHAT),
    }
}

struct OpenAiChatCodec;

fn openai_message(message: &InferenceMessage, include_reasoning: bool) -> Result<Value, Error> {
    match message.role {
        InferenceRole::System | InferenceRole::User => {
            if message.tool_calls.is_some()
                || message.tool_call_id.is_some()
                || message.thinking.is_some()
                || message.reasoning_items.is_some()
            {
                return Err(Error::InvalidInput);
            }
            let content = message.content.as_deref().ok_or(Error::InvalidInput)?;
            let role = if matches!(message.role, InferenceRole::System) {
                "system"
            } else {
                "user"
            };
            Ok(json!({ "role": role, "content": content }))
        }
        InferenceRole::Assistant => {
            if message.tool_call_id.is_some() || message.reasoning_items.is_some() {
                return Err(Error::InvalidInput);
            }
            let mut value = serde_json::Map::new();
            value.insert("role".into(), "assistant".into());
            value.insert(
                "content".into(),
                match message.content.as_deref() {
                    Some(text) if !text.is_empty() => Value::String(text.to_owned()),
                    _ => Value::Null,
                },
            );
            if include_reasoning
                && message.tool_calls.is_some()
                && let Some(thinking) = message.thinking.as_deref()
                && !thinking.trim().is_empty()
            {
                value.insert(
                    "reasoning_content".into(),
                    Value::String(thinking.to_owned()),
                );
            }
            if let Some(calls) = &message.tool_calls {
                if calls.is_empty() {
                    return Err(Error::InvalidInput);
                }
                let calls = calls
                    .iter()
                    .map(|call| {
                        json!({
                            "id": &call.id,
                            "type": "function",
                            "function": {
                                "name": &call.name,
                                "arguments": call.arguments.to_string(),
                            }
                        })
                    })
                    .collect::<Vec<_>>();
                value.insert("tool_calls".into(), Value::Array(calls));
            }
            Ok(Value::Object(value))
        }
        InferenceRole::Tool => {
            if message.tool_calls.is_some()
                || message.thinking.is_some()
                || message.reasoning_items.is_some()
            {
                return Err(Error::InvalidInput);
            }
            let id = message.tool_call_id.as_deref().ok_or(Error::InvalidInput)?;
            let content = message.content.as_deref().ok_or(Error::InvalidInput)?;
            Ok(json!({ "role": "tool", "tool_call_id": id, "content": content }))
        }
    }
}

impl ToolCallingCodec for OpenAiChatCodec {
    fn encode_request(
        &self,
        request: &mut Value,
        messages: &[InferenceMessage],
        tools: &[InferenceTool],
    ) -> Result<(), Error> {
        let last_user = messages
            .iter()
            .rposition(|message| matches!(message.role, InferenceRole::User));
        request["messages"] = messages
            .iter()
            .enumerate()
            .map(|(index, message)| openai_message(message, last_user.is_none_or(|u| index > u)))
            .collect::<Result<Vec<_>, _>>()?
            .into();
        if !tools.is_empty() {
            let definitions = tools
                .iter()
                .map(|tool| {
                    json!({
                        "type": "function",
                        "function": {
                            "name": &tool.name,
                            "description": &tool.description,
                            "parameters": &tool.input_schema,
                        }
                    })
                })
                .collect::<Vec<_>>();
            request["tools"] = definitions.into();
        }
        Ok(())
    }

    fn decode_response(
        &self,
        reply: &Value,
        mode: ReplyMode<'_>,
        content_echo: &dyn Fn(&str) -> bool,
        token_echo: &dyn Fn(&str) -> bool,
    ) -> Result<ToolChatReply, ReplyError> {
        use ProviderError::*;
        // Check terminal outcomes before looking at potentially partial content,
        // arguments or usage. Some gateways report errors with HTTP 200.
        if !reply["error"].is_null() {
            return Err(ProviderError::embedded(&reply["error"]).at("error", "absent or null"));
        }
        let Some([choice]) = reply["choices"].as_array().map(Vec::as_slice) else {
            return Err(InvalidResponse
                .at("choices", "exactly one choice")
                .received(&reply["choices"]));
        };
        if !choice["error"].is_null() {
            return Err(
                ProviderError::embedded(&choice["error"]).at("choices[0].error", "absent or null")
            );
        }
        const FINISH: &str = "choices[0].finish_reason";
        let reason = match &choice["finish_reason"] {
            Value::Null => None,
            Value::String(value) => Some(value.as_str()),
            value => return Err(InvalidResponse.at(FINISH, "string or null").received(value)),
        };
        let message = &choice["message"];
        match reason {
            Some("length") => return Err(CompletionTruncated.at(FINISH, "complete output")),
            Some("error") => return Err(CompletionError.at(FINISH, "successful completion")),
            Some("function_call") => {
                return Err(
                    InvalidToolCall.at(FINISH, "tool_calls instead of legacy function_call")
                );
            }
            Some("stop" | "tool_calls" | "content_filter") | None => {}
            _ => return Err(InvalidResponse.at(FINISH, "stop or tool_calls")),
        }

        let text_field = |key: &'static str, field: &'static str| match &message[key] {
            Value::Null => Ok(""),
            Value::String(value) => Ok(value.as_str()),
            value => Err(InvalidResponse.at(field, "string or null").received(value)),
        };
        // A provider can pair content_filter with an explicit model refusal.
        if !text_field("refusal", "message.refusal")?.is_empty() {
            return Err(ModelRefusal.at("message.refusal", "absent, empty or null"));
        }
        if reason == Some("content_filter") {
            return Err(ContentFiltered.at(FINISH, "unfiltered output"));
        }
        if !message.is_object() {
            return Err(InvalidResponse
                .at("choices[0].message", "assistant message object")
                .received(message));
        }
        if !message["role"].is_null() && message["role"] != "assistant" {
            return Err(InvalidResponse.at("message.role", "assistant"));
        }
        if !message["function_call"].is_null() {
            return Err(InvalidToolCall.at("message.function_call", "modern tool_calls"));
        }
        let content = text_field("content", "message.content")?;
        if content_echo(content) {
            return Err(InvalidResponse.at("message.content", "text without provider credentials"));
        }
        if content.len() > MAX_CONTENT_BYTES {
            return Err(InvalidResponse
                .at("message.content", "at most 32768 bytes")
                .received_bytes(content.len()));
        }
        // Plain chat has never requested or exposed provider reasoning.
        // OpenAI-compatible gateways use either `reasoning_content` (DeepSeek,
        // vLLM) or `reasoning` (OpenRouter, newer vLLM).
        let (raw_thinking, thinking_field, tools) = match mode {
            ReplyMode::Plain => ("", "message.reasoning_content", &[][..]),
            ReplyMode::Chat(tools) => {
                let reasoning_content =
                    text_field("reasoning_content", "message.reasoning_content")?;
                if !reasoning_content.trim().is_empty() {
                    (reasoning_content, "message.reasoning_content", tools)
                } else if let Some(reasoning) = message["reasoning"].as_str() {
                    (reasoning, "message.reasoning", tools)
                } else {
                    (reasoning_content, "message.reasoning_content", tools)
                }
            }
        };
        if content_echo(raw_thinking) {
            return Err(
                InvalidResponse.at(thinking_field, "reasoning without provider credentials")
            );
        }
        let thinking = if raw_thinking.trim().is_empty() {
            None
        } else if raw_thinking.len() > MAX_THINKING_BYTES {
            tracing::info!(
                bytes = raw_thinking.len(),
                limit = MAX_THINKING_BYTES,
                "truncated oversized provider reasoning"
            );
            Some(truncate_thinking(raw_thinking, MAX_THINKING_BYTES))
        } else {
            Some(raw_thinking.to_owned())
        };
        let raw_calls = match (&message["tool_calls"], mode) {
            (Value::Null, _) => &[][..],
            (Value::Array(calls), _) if calls.is_empty() => &[][..],
            (Value::Array(_), ReplyMode::Plain) => {
                return Err(InvalidToolCall.at(
                    "message.tool_calls",
                    "absent or null when no tools are requested",
                ));
            }
            (Value::Array(calls), ReplyMode::Chat(_)) if calls.len() <= MAX_TOOL_CALLS => {
                calls.as_slice()
            }
            (Value::Array(calls), ReplyMode::Chat(_)) if calls.iter().all(Value::is_object) => {
                return Err(TooManyToolCalls
                    .at("message.tool_calls", "array of at most 32 calls")
                    .received_count(calls.len(), "call", "calls"));
            }
            (Value::Array(_), ReplyMode::Chat(_)) => {
                return Err(InvalidToolCall.at("message.tool_calls", "array of tool call objects"));
            }
            (value, _) => {
                return Err(InvalidToolCall
                    .at("message.tool_calls", "array of tool calls or null")
                    .received(value));
            }
        };
        let tool_calls = if raw_calls.is_empty() {
            if reason == Some("tool_calls") {
                return Err(
                    InvalidToolCall.at("message.tool_calls", "nonempty array for tool_calls")
                );
            }
            if content.trim().is_empty() {
                return Err(
                    EmptyCompletion.at("message.content", "nonempty text when no tools are called")
                );
            }
            None
        } else {
            Some(decode_calls(raw_calls, tools, token_echo)?)
        };
        Ok(ToolChatReply {
            text: content.to_owned(),
            thinking,
            tool_calls,
        })
    }
}

fn truncate_thinking(thinking: &str, limit: usize) -> String {
    if thinking.len() <= limit {
        return thinking.to_owned();
    }
    let max_note = format!("\n[reasoning truncated: {} bytes omitted]", thinking.len());
    if limit < max_note.len() {
        let end = thinking.floor_char_boundary(limit);
        return thinking[..end].to_owned();
    }
    let budget = limit - max_note.len();
    let end = thinking.floor_char_boundary(budget);
    let omitted = thinking.len() - end;
    let note = format!("\n[reasoning truncated: {omitted} bytes omitted]");
    debug_assert!(end + note.len() <= limit);
    let mut out = String::with_capacity(end + note.len());
    out.push_str(&thinking[..end]);
    out.push_str(&note);
    out
}

fn decode_calls(
    raw_calls: &[Value],
    tools: &[InferenceTool],
    token_echo: &dyn Fn(&str) -> bool,
) -> Result<Vec<InferenceToolCall>, ReplyError> {
    use ProviderError::InvalidToolCall;
    let mut seen = BTreeSet::new();
    let mut calls = Vec::with_capacity(raw_calls.len());
    let mut total_raw = 0usize;
    let mut total_encoded = 0usize;
    for call in raw_calls {
        if !call.is_object() {
            return Err(InvalidToolCall
                .at("tool_calls[]", "tool call object")
                .received(call));
        }
        if !call["type"].is_null() && call["type"] != "function" {
            return Err(InvalidToolCall
                .at("tool_calls[].type", "function")
                .received(&call["type"]));
        }
        let id = call["id"].as_str().ok_or_else(|| {
            InvalidToolCall
                .at("tool_calls[].id", "valid call ID")
                .received(&call["id"])
        })?;
        if token_echo(id) {
            return Err(
                InvalidToolCall.at("tool_calls[].id", "call ID without provider credentials")
            );
        }
        if !valid_tool_call_id(id) {
            return Err(InvalidToolCall.at("tool_calls[].id", "valid call ID"));
        }
        if !seen.insert(id) {
            return Err(InvalidToolCall.at("tool_calls[].id", "unique call ID"));
        }
        let function = &call["function"];
        if !function.is_object() {
            return Err(InvalidToolCall
                .at("tool_calls[].function", "function object")
                .received(function));
        }
        let name = function["name"].as_str().ok_or_else(|| {
            InvalidToolCall
                .at("tool_calls[].function.name", "a requested function name")
                .received(&function["name"])
        })?;
        if token_echo(name) {
            return Err(InvalidToolCall.at(
                "tool_calls[].function.name",
                "function name without provider credentials",
            ));
        }
        if !valid_tool_name(name) || !tools.iter().any(|tool| tool.name == name) {
            return Err(
                InvalidToolCall.at("tool_calls[].function.name", "a requested function name")
            );
        }
        const ARGS: &str = "tool_calls[].function.arguments";
        let invalid_arguments = || InvalidToolCall.at(ARGS, "JSON object encoded as a string");
        let raw = function["arguments"]
            .as_str()
            .ok_or_else(|| invalid_arguments().received(&function["arguments"]))?
            .trim();
        let raw = if raw.is_empty() { "{}" } else { raw };
        if token_echo(raw) {
            return Err(InvalidToolCall.at(ARGS, "arguments without provider credentials"));
        }
        if raw.len() > MAX_TOOL_ARGUMENT_BYTES {
            return Err(InvalidToolCall
                .at(ARGS, "at most 16384 bytes per tool call")
                .received_bytes(raw.len()));
        }
        total_raw += raw.len();
        if total_raw > MAX_TOOL_CALL_BYTES {
            return Err(InvalidToolCall
                .at(ARGS, "at most 65536 bytes across all tool calls")
                .received_bytes(total_raw));
        }
        let arguments: Value = serde_json::from_str(raw).map_err(|_| invalid_arguments())?;
        if !arguments.is_object() {
            return Err(invalid_arguments().received(&arguments));
        }
        let encoded = serde_json::to_vec(&arguments).map_err(|_| invalid_arguments())?;
        if encoded.len() > MAX_TOOL_ARGUMENT_BYTES {
            return Err(InvalidToolCall
                .at(ARGS, "at most 16384 bytes per tool call")
                .received_bytes(encoded.len()));
        }
        total_encoded += encoded.len();
        if total_encoded > MAX_TOOL_CALL_BYTES {
            return Err(InvalidToolCall
                .at(ARGS, "at most 65536 bytes across all tool calls")
                .received_bytes(total_encoded));
        }
        // JSON escapes can hide a credential until the arguments are decoded.
        if raw.contains('\\') && echoes_in_json(&arguments, token_echo) {
            return Err(InvalidToolCall.at(ARGS, "arguments without provider credentials"));
        }
        calls.push(InferenceToolCall {
            id: id.to_owned(),
            name: name.to_owned(),
            arguments,
        });
    }
    Ok(calls)
}

fn echoes_in_json(value: &Value, echoes: &dyn Fn(&str) -> bool) -> bool {
    match value {
        Value::String(s) => echoes(s),
        Value::Array(items) => items.iter().any(|item| echoes_in_json(item, echoes)),
        Value::Object(fields) => fields
            .iter()
            .any(|(name, value)| echoes(name) || echoes_in_json(value, echoes)),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn openai_chat_codec_translates_canonical_tools_and_rejects_unknown_calls() {
        let codec = codec(ToolCallingMode::OpenAiChat).ok().unwrap();
        let messages: Vec<InferenceMessage> = [
            json!({"role":"system","content":"instructions"}),
            json!({"role":"user","content":"brief"}),
            json!({
                "role":"assistant",
                "content":"",
                "tool_calls":[{"id":"call_1","name":"http","arguments":{"method":"GET"}}]
            }),
            json!({"role":"tool","tool_call_id":"call_1","content":"HTTP 200"}),
        ]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let tools: Vec<InferenceTool> = [json!({
            "name":"http",
            "description":"Fetch the target.",
            "inputSchema":{"type":"object","properties":{"method":{"type":"string"}}}
        })]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let mut request = json!({"model":"m","stream":false});
        codec
            .encode_request(&mut request, &messages, &tools)
            .ok()
            .unwrap();
        assert_eq!(
            request["messages"][2]["tool_calls"][0]["function"]["arguments"],
            "{\"method\":\"GET\"}"
        );
        assert_eq!(request["tools"][0]["function"]["name"], "http");
        assert_eq!(
            request["tools"][0]["function"]["parameters"]["type"],
            "object"
        );

        let reply = json!({
            "choices":[{
                "message":{
                    "role":"assistant",
                    "content":"checking",
                    "reasoning_content":"thinking step",
                    "tool_calls":[{
                        "id":"call_2",
                        "type":"function",
                        "function":{"name":"http","arguments":"{\"path\":\"/next\"}"}
                    }]
                },
                "finish_reason":"tool_calls"
            }]
        });
        let decoded = codec
            .decode_response(&reply, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .ok()
            .unwrap();
        assert_eq!(decoded.text, "checking");
        assert_eq!(decoded.thinking.as_deref(), Some("thinking step"));
        let calls = decoded.tool_calls.unwrap();
        assert_eq!(calls[0].id, "call_2");
        assert_eq!(calls[0].arguments["path"], json!("/next"));

        let unknown = json!({
            "choices":[{
                "message":{"role":"assistant","content":"","tool_calls":[{
                    "id":"call_2","type":"function",
                    "function":{"name":"other","arguments":"{}"}
                }]},
                "finish_reason":"tool_calls"
            }]
        });
        assert!(matches!(
            codec.decode_response(&unknown, ReplyMode::Chat(&tools), &|_| false, &|_| false),
            Err(ReplyError {
                error: ProviderError::InvalidToolCall,
                field: "tool_calls[].function.name",
                ..
            })
        ));
    }

    #[test]
    fn reasoning_truncates_on_utf8_boundary_after_full_credential_check() {
        let codec = codec(ToolCallingMode::OpenAiChat).ok().unwrap();
        let tools: Vec<InferenceTool> = [json!({
            "name":"http",
            "description":"Fetch the target.",
            "inputSchema":{"type":"object"}
        })]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let long_reasoning = "é".repeat(MAX_THINKING_BYTES);
        let reply = json!({
            "choices":[{
                "message":{"role":"assistant","content":"done","reasoning_content":long_reasoning},
                "finish_reason":"stop"
            }]
        });
        let decoded = codec
            .decode_response(&reply, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .ok()
            .unwrap();
        let thinking = decoded.thinking.unwrap();
        assert!(thinking.len() <= MAX_THINKING_BYTES);
        assert!(thinking.contains("\n[reasoning truncated: "));
        assert!(thinking.ends_with(" bytes omitted]"));

        let secret = "sk-tail-secret-value";
        let secret_after_limit = format!("{}{secret}", "a".repeat(MAX_THINKING_BYTES + 128));
        let leaked = json!({
            "choices":[{
                "message":{"role":"assistant","content":"done","reasoning_content":secret_after_limit},
                "finish_reason":"stop"
            }]
        });
        let err = codec
            .decode_response(
                &leaked,
                ReplyMode::Chat(&tools),
                &|value| value.contains(secret),
                &|_| false,
            )
            .err()
            .unwrap();
        assert_eq!(err.error, ProviderError::InvalidResponse);
        assert_eq!(err.field, "message.reasoning_content");
        assert_eq!(err.expected, "reasoning without provider credentials");
    }

    #[test]
    fn tool_call_limit_accepts_32_and_reports_exact_count_when_exceeded() {
        let codec = codec(ToolCallingMode::OpenAiChat).ok().unwrap();
        let tools: Vec<InferenceTool> = [json!({
            "name":"http",
            "description":"Fetch the target.",
            "inputSchema":{"type":"object"}
        })]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let make_calls = |count: usize| {
            (0..count)
                .map(|i| {
                    json!({
                        "id": format!("call_{i}"),
                        "type": "function",
                        "function": {"name": "http", "arguments": "{}"}
                    })
                })
                .collect::<Vec<_>>()
        };
        let ok_reply = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":make_calls(MAX_TOOL_CALLS)},
                "finish_reason":"tool_calls"
            }]
        });
        let decoded = codec
            .decode_response(&ok_reply, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .ok()
            .unwrap();
        assert_eq!(decoded.tool_calls.unwrap().len(), MAX_TOOL_CALLS);

        let too_many = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":make_calls(MAX_TOOL_CALLS + 1)},
                "finish_reason":"tool_calls"
            }]
        });
        let err = codec
            .decode_response(&too_many, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .err()
            .unwrap();
        assert_eq!(err.error, ProviderError::TooManyToolCalls);
        assert_eq!(err.field, "message.tool_calls");
        assert_eq!(err.received.as_deref(), Some("33 calls"));

        let wrong_type = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":{}},
                "finish_reason":"tool_calls"
            }]
        });
        let err = codec
            .decode_response(&wrong_type, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .err()
            .unwrap();
        assert_eq!(err.error, ProviderError::InvalidToolCall);
        assert_eq!(err.field, "message.tool_calls");
        assert_eq!(err.received.as_deref(), Some("object"));

        // Plain mode and non-object arrays report InvalidToolCall, never TooManyToolCalls.
        let plain_err = codec
            .decode_response(&too_many, ReplyMode::Plain, &|_| false, &|_| false)
            .err()
            .unwrap();
        assert_eq!(plain_err.error, ProviderError::InvalidToolCall);
        let non_objects = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":vec![json!(1); MAX_TOOL_CALLS + 1]},
                "finish_reason":"tool_calls"
            }]
        });
        let non_object_err = codec
            .decode_response(&non_objects, ReplyMode::Chat(&tools), &|_| false, &|_| {
                false
            })
            .err()
            .unwrap();
        assert_eq!(non_object_err.error, ProviderError::InvalidToolCall);
    }

    #[test]
    fn openai_compat_handles_reasoning_fallback_stop_with_tools_null_content_and_replay() {
        let codec = codec(ToolCallingMode::OpenAiChat).ok().unwrap();
        let tools: Vec<InferenceTool> = [json!({
            "name":"http",
            "description":"Fetch the target.",
            "inputSchema":{"type":"object"}
        })]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();

        // OpenRouter / vLLM style `message.reasoning` + `finish_reason: "stop"` with tool_calls.
        let long_reasoning = "r".repeat(MAX_THINKING_BYTES + 100);
        let reply = json!({
            "choices":[{
                "message":{
                    "role":"assistant",
                    "content":null,
                    "reasoning":long_reasoning,
                    "tool_calls":[{
                        "id":"call_stop",
                        "type":"function",
                        "function":{"name":"http","arguments":"{\"path\":\"/\"}"}
                    }]
                },
                "finish_reason":"stop"
            }]
        });
        let decoded = codec
            .decode_response(&reply, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .ok()
            .unwrap();
        let thinking = decoded.thinking.unwrap();
        assert!(thinking.len() <= MAX_THINKING_BYTES);
        assert!(thinking.ends_with(" bytes omitted]"));
        assert_eq!(decoded.tool_calls.as_ref().unwrap().len(), 1);

        // Secret echo in `message.reasoning` is rejected with the matching field label.
        let leaked = json!({
            "choices":[{
                "message":{"role":"assistant","content":"ok","reasoning":"secret-key-value"},
                "finish_reason":"stop"
            }]
        });
        let err = codec
            .decode_response(
                &leaked,
                ReplyMode::Chat(&tools),
                &|value| value.contains("secret-key-value"),
                &|_| false,
            )
            .err()
            .unwrap();
        assert_eq!(err.field, "message.reasoning");

        // Wrong-type content and tool_call fields carry qualified field paths and JSON types.
        let bad_content = json!({"choices":[{"message":{"role":"assistant","content":123}}]});
        let err = codec
            .decode_response(&bad_content, ReplyMode::Chat(&tools), &|_| false, &|_| {
                false
            })
            .err()
            .unwrap();
        assert_eq!(err.field, "message.content");
        assert_eq!(err.received.as_deref(), Some("number"));

        let bad_id = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":[{"id":42,"function":{"name":"http","arguments":"{}"}}]},
                "finish_reason":"tool_calls"
            }]
        });
        let err = codec
            .decode_response(&bad_id, ReplyMode::Chat(&tools), &|_| false, &|_| false)
            .err()
            .unwrap();
        assert_eq!(err.field, "tool_calls[].id");
        assert_eq!(err.received.as_deref(), Some("number"));

        // `truncate_thinking` stays bounded and panic-free even for tiny limits.
        for limit in [0, 1, 5, 16, 40] {
            let truncated = truncate_thinking("éééééééééééééééééééééééééééééé", limit);
            assert!(truncated.len() <= limit);
        }

        // Round-trip: 32 decoded calls totaling nearly 64 KiB of arguments with long IDs
        // replay cleanly through EvaluationInference::validate() and encode content: null.
        let payload = "x".repeat(2000);
        let calls_json: Vec<Value> = (0..MAX_TOOL_CALLS)
            .map(|i| {
                json!({
                    "id": format!("call_{i:02}_{}", "a".repeat(64)),
                    "type": "function",
                    "function": {"name": "http", "arguments": json!({"p": payload}).to_string()}
                })
            })
            .collect();
        let batch_reply = json!({
            "choices":[{
                "message":{"role":"assistant","content":null,"tool_calls":calls_json},
                "finish_reason":"tool_calls"
            }]
        });
        let batch = codec
            .decode_response(&batch_reply, ReplyMode::Chat(&tools), &|_| false, &|_| {
                false
            })
            .ok()
            .unwrap();
        let decoded_calls = batch.tool_calls.unwrap();
        assert_eq!(decoded_calls.len(), MAX_TOOL_CALLS);

        let mut replay_messages = vec![
            InferenceMessage {
                role: InferenceRole::System,
                content: Some("instructions".into()),
                thinking: None,
                reasoning_items: None,
                tool_calls: None,
                tool_call_id: None,
            },
            InferenceMessage {
                role: InferenceRole::User,
                content: Some("brief".into()),
                thinking: None,
                reasoning_items: None,
                tool_calls: None,
                tool_call_id: None,
            },
            InferenceMessage {
                role: InferenceRole::Assistant,
                content: None,
                thinking: Some("planning 32 calls".into()),
                reasoning_items: None,
                tool_calls: Some(decoded_calls.clone()),
                tool_call_id: None,
            },
        ];
        for call in &decoded_calls {
            replay_messages.push(InferenceMessage {
                role: InferenceRole::Tool,
                content: Some("HTTP 200".into()),
                thinking: None,
                reasoning_items: None,
                tool_calls: None,
                tool_call_id: Some(call.id.clone()),
            });
        }
        let replay = crate::evaluation::EvaluationInference {
            run_id: uuid::Uuid::new_v4(),
            prompt: None,
            messages: Some(replay_messages.clone()),
            tools: Some(tools.clone()),
        };
        assert!(replay.validate().is_ok());
        let mut encoded_request = json!({"model": "m", "stream": false});
        codec
            .encode_request(&mut encoded_request, &replay_messages, &tools)
            .ok()
            .unwrap();
        assert_eq!(encoded_request["messages"][2]["content"], Value::Null);
        assert_eq!(
            encoded_request["messages"][2]["reasoning_content"],
            json!("planning 32 calls")
        );

        // Reasoning before the latest user turn is omitted; reasoning after it is preserved.
        let multi_turn: Vec<InferenceMessage> = [
            json!({"role":"system","content":"instructions"}),
            json!({"role":"user","content":"first"}),
            json!({
                "role":"assistant",
                "thinking":"old thought",
                "tool_calls":[{"id":"call_old","name":"http","arguments":{}}]
            }),
            json!({"role":"tool","tool_call_id":"call_old","content":"ok"}),
            json!({"role":"user","content":"second"}),
            json!({
                "role":"assistant",
                "thinking":"current thought",
                "tool_calls":[{"id":"call_cur","name":"http","arguments":{}}]
            }),
            json!({"role":"tool","tool_call_id":"call_cur","content":"ok"}),
        ]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let mut multi_req = json!({"model": "m", "stream": false});
        codec
            .encode_request(&mut multi_req, &multi_turn, &tools)
            .ok()
            .unwrap();
        assert!(multi_req["messages"][2].get("reasoning_content").is_none());
        assert_eq!(
            multi_req["messages"][5]["reasoning_content"],
            json!("current thought")
        );

        // Chat Completions rejects Responses-only encrypted reasoning_items.
        let with_encrypted: Vec<InferenceMessage> = [
            json!({"role":"user","content":"brief"}),
            json!({
                "role":"assistant",
                "content":"ok",
                "reasoning_items":[{"id":"rs_1","encrypted_content":"opaque"}]
            }),
        ]
        .into_iter()
        .map(|value| serde_json::from_value(value).unwrap())
        .collect();
        let mut encrypted_req = json!({"model": "m", "stream": false});
        assert!(matches!(
            codec.encode_request(&mut encrypted_req, &with_encrypted, &tools),
            Err(Error::InvalidInput)
        ));
    }

    #[test]
    fn openapi_schema_limits_match_rust_constants() {
        let (_, spec) = crate::routes::api();
        let value = serde_json::to_value(spec).unwrap();
        let schemas = &value["components"]["schemas"];
        assert_eq!(
            schemas["Completion"]["properties"]["text"]["maxLength"],
            json!(MAX_CONTENT_BYTES)
        );
        assert_eq!(
            schemas["Completion"]["properties"]["thinking"]["maxLength"],
            json!(MAX_THINKING_BYTES)
        );
        assert_eq!(
            schemas["Completion"]["properties"]["tool_calls"]["maxItems"],
            json!(MAX_TOOL_CALLS)
        );
        assert_eq!(
            schemas["InferenceMessage"]["properties"]["content"]["maxLength"],
            json!(MAX_MESSAGE_BYTES)
        );
        assert_eq!(
            schemas["InferenceMessage"]["properties"]["thinking"]["maxLength"],
            json!(MAX_THINKING_BYTES)
        );
        assert_eq!(
            schemas["InferenceMessage"]["properties"]["reasoning_items"]["maxItems"],
            json!(MAX_REASONING_ITEMS)
        );
        assert_eq!(
            schemas["InferenceReasoningItem"]["properties"]["encrypted_content"]["maxLength"],
            json!(MAX_ENCRYPTED_REASONING_BYTES)
        );
        assert_eq!(
            schemas["InferenceMessage"]["properties"]["tool_calls"]["maxItems"],
            json!(MAX_TOOL_CALLS)
        );
        assert_eq!(
            schemas["EvaluationInference"]["properties"]["messages"]["maxItems"],
            json!(MAX_INFERENCE_MESSAGES)
        );
        assert_eq!(
            schemas["EvaluationInference"]["properties"]["tools"]["maxItems"],
            json!(MAX_INFERENCE_TOOLS)
        );
    }
}
