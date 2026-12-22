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
        deserialize_with = "crate::model::present_objects",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, max_items = 8)]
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

fn openai_message(message: &InferenceMessage) -> Result<Value, Error> {
    match message.role {
        InferenceRole::System | InferenceRole::User => {
            if message.tool_calls.is_some() || message.tool_call_id.is_some() {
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
            if message.tool_call_id.is_some() {
                return Err(Error::InvalidInput);
            }
            let mut value = serde_json::Map::new();
            value.insert("role".into(), "assistant".into());
            value.insert(
                "content".into(),
                Value::String(message.content.clone().unwrap_or_default()),
            );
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
            if message.tool_calls.is_some() {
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
        request["messages"] = messages
            .iter()
            .map(openai_message)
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

        let text_field = |name: &'static str| match &message[name] {
            Value::Null => Ok(""),
            Value::String(value) => Ok(value.as_str()),
            value => Err(InvalidResponse.at(name, "string or null").received(value)),
        };
        // A provider can pair content_filter with an explicit model refusal.
        if !text_field("refusal")?.is_empty() {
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
        let content = text_field("content")?;
        if content.len() > 16384 || content_echo(content) {
            return Err(
                InvalidResponse.at("message.content", "at most 16384 bytes without credentials")
            );
        }
        // Plain chat has never requested or exposed provider reasoning.
        let (thinking, tools) = match mode {
            ReplyMode::Plain => ("", &[][..]),
            ReplyMode::Chat(tools) => (text_field("reasoning_content")?, tools),
        };
        if thinking.len() > 32768 || content_echo(thinking) {
            return Err(InvalidResponse.at(
                "message.reasoning_content",
                "at most 32768 bytes without credentials",
            ));
        }
        let raw_calls = match &message["tool_calls"] {
            Value::Null => &[][..],
            Value::Array(calls) if calls.len() <= 8 => calls.as_slice(),
            value => {
                return Err(InvalidToolCall
                    .at("message.tool_calls", "array of at most 8 calls")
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
            if reason == Some("stop") {
                return Err(InvalidToolCall.at(FINISH, "tool_calls for a function call"));
            }
            Some(decode_calls(raw_calls, tools, token_echo)?)
        };
        Ok(ToolChatReply {
            text: content.to_owned(),
            thinking: (!thinking.trim().is_empty()).then(|| thinking.to_owned()),
            tool_calls,
        })
    }
}

fn decode_calls(
    raw_calls: &[Value],
    tools: &[InferenceTool],
    token_echo: &dyn Fn(&str) -> bool,
) -> Result<Vec<InferenceToolCall>, ReplyError> {
    use ProviderError::InvalidToolCall;
    let mut seen = BTreeSet::new();
    let mut calls = Vec::with_capacity(raw_calls.len());
    let mut total = 0usize;
    for call in raw_calls {
        if !call["type"].is_null() && call["type"] != "function" {
            return Err(InvalidToolCall.at("tool_calls[].type", "function"));
        }
        let id = call["id"].as_str().unwrap_or_default();
        if !valid_tool_call_id(id) || !seen.insert(id) || token_echo(id) {
            return Err(InvalidToolCall.at(
                "tool_calls[].id",
                "unique valid call ID without credentials",
            ));
        }
        let function = &call["function"];
        let name = function["name"].as_str().unwrap_or_default();
        if !valid_tool_name(name) || !tools.iter().any(|tool| tool.name == name) || token_echo(name)
        {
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
        total += raw.len();
        if raw.len() > 16384 || total > 64 * 1024 || token_echo(raw) {
            return Err(InvalidToolCall.at(
                ARGS,
                "at most 16 KiB per call and 64 KiB total without credentials",
            ));
        }
        let arguments: Value = serde_json::from_str(raw).map_err(|_| invalid_arguments())?;
        if !arguments.is_object() {
            return Err(invalid_arguments().received(&arguments));
        }
        // JSON escapes can hide a credential until the arguments are decoded.
        if raw.contains('\\') && echoes_in_json(&arguments, token_echo) {
            return Err(InvalidToolCall.at(ARGS, "arguments without credentials"));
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
}
