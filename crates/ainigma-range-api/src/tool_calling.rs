//! Provider-neutral tool-calling contract and protocol codecs.
//!
//! The runner exchanges canonical messages and MCP-shaped tool definitions
//! with the API. Each codec translates those types to one provider wire
//! protocol, including request encoding and response decoding/validation.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use utoipa::ToSchema;

use crate::{error::Error, model::JsonObject};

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
        allowed_tools: &BTreeSet<&str>,
        content_echo: &dyn Fn(&str) -> bool,
        token_echo: &dyn Fn(&str) -> bool,
    ) -> Result<ToolChatReply, Error>;
}

static OPENAI_CHAT: OpenAiChatCodec = OpenAiChatCodec;

pub(crate) fn codec(mode: ToolCallingMode) -> Result<&'static dyn ToolCallingCodec, Error> {
    match mode {
        ToolCallingMode::OpenAiChat => Ok(&OPENAI_CHAT),
    }
}

struct OpenAiChatCodec;

#[derive(Deserialize)]
struct OpenAiReply {
    choices: [JsonObject<OpenAiChoice>; 1],
}

#[derive(Deserialize)]
struct OpenAiChoice {
    message: JsonObject<OpenAiMessage>,
    finish_reason: Option<String>,
}

#[derive(Deserialize)]
struct OpenAiMessage {
    role: Option<String>,
    #[serde(default)]
    content: Option<String>,
    #[serde(default)]
    reasoning_content: Option<String>,
    #[serde(default)]
    tool_calls: Option<Vec<JsonObject<OpenAiToolCall>>>,
}

#[derive(Deserialize)]
struct OpenAiToolCall {
    id: String,
    #[serde(rename = "type")]
    kind: Option<String>,
    function: JsonObject<OpenAiFunction>,
}

#[derive(Deserialize)]
struct OpenAiFunction {
    name: String,
    arguments: String,
}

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
        allowed_tools: &BTreeSet<&str>,
        content_echo: &dyn Fn(&str) -> bool,
        token_echo: &dyn Fn(&str) -> bool,
    ) -> Result<ToolChatReply, Error> {
        let reply: OpenAiReply =
            serde_json::from_value(reply.clone()).map_err(|_| Error::Unavailable)?;
        let [JsonObject(choice)] = reply.choices;
        let JsonObject(message) = choice.message;
        if message
            .role
            .as_deref()
            .is_some_and(|role| role != "assistant")
        {
            return Err(Error::Unavailable);
        }
        let content = message.content.unwrap_or_default();
        if content.len() > 16384 || content_echo(&content) {
            return Err(Error::Unavailable);
        }
        let thinking = message
            .reasoning_content
            .filter(|value| !value.trim().is_empty());
        if thinking
            .as_ref()
            .is_some_and(|value| value.len() > 32768 || content_echo(value) || token_echo(value))
        {
            return Err(Error::Unavailable);
        }
        let raw_calls = message.tool_calls.unwrap_or_default();
        let (text, tool_calls) = if raw_calls.is_empty() {
            if choice
                .finish_reason
                .as_deref()
                .is_some_and(|reason| reason != "stop")
                || content.trim().is_empty()
            {
                return Err(Error::Unavailable);
            }
            (content, None)
        } else {
            if !matches!(choice.finish_reason.as_deref(), None | Some("tool_calls"))
                || raw_calls.len() > 8
            {
                return Err(Error::Unavailable);
            }
            let mut seen = BTreeSet::new();
            let mut calls = Vec::with_capacity(raw_calls.len());
            let mut total = 0usize;
            for JsonObject(call) in raw_calls {
                if call.kind.as_deref().is_some_and(|kind| kind != "function")
                    || !valid_tool_call_id(&call.id)
                    || !seen.insert(call.id.clone())
                    || token_echo(&call.id)
                {
                    return Err(Error::Unavailable);
                }
                let JsonObject(function) = call.function;
                if !valid_tool_name(&function.name)
                    || !allowed_tools.contains(function.name.as_str())
                    || token_echo(&function.name)
                {
                    return Err(Error::Unavailable);
                }
                let raw = function.arguments.trim();
                let raw = if raw.is_empty() { "{}" } else { raw };
                if raw.len() > 16384 || token_echo(raw) {
                    return Err(Error::Unavailable);
                }
                let arguments: Value = serde_json::from_str(raw).map_err(|_| Error::Unavailable)?;
                if !arguments.is_object() {
                    return Err(Error::Unavailable);
                }
                total += raw.len();
                if total > 64 * 1024 {
                    return Err(Error::Unavailable);
                }
                calls.push(InferenceToolCall {
                    id: call.id,
                    name: function.name,
                    arguments,
                });
            }
            (content, Some(calls))
        };
        Ok(ToolChatReply {
            text,
            thinking,
            tool_calls,
        })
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
        let allowed: BTreeSet<&str> = ["http"].into_iter().collect();
        let decoded = codec
            .decode_response(&reply, &allowed, &|_| false, &|_| false)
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
            codec.decode_response(&unknown, &allowed, &|_| false, &|_| false),
            Err(Error::Unavailable)
        ));
    }
}
