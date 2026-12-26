//! The verified grant determines the provider and account. The caller owns
//! authorization and refresh. There is no cross-profile fallback.
mod diagnostics;
mod stream;

use diagnostics::{Diagnostics, parse_error};

use std::{
    collections::{BTreeSet, HashSet},
    sync::LazyLock,
    time::Duration,
};

use reqwest::{
    Client, RequestBuilder, Response, StatusCode,
    header::{ACCEPT, CACHE_CONTROL, CONTENT_TYPE, HeaderValue, USER_AGENT},
};
use secrecy::ExposeSecret;
use serde::Deserialize;
use serde_json::{Value, json, value::RawValue};

use crate::{
    catalog::{token, valid_name},
    compatible::Completion,
    model::JsonObject,
    subscription::Access,
    tool_calling::{InferenceMessage, InferenceRole, InferenceTool},
};

use crate::evaluation::EXECUTION;

const CODEX_VERSION: &str = "0.171.0";
const JSON: &str = "application/json";
const EVENTS: &str = "text/event-stream";
const MAX_BYTES: usize = 4 * 1024 * 1024;

/// Only explicit provider signals can stop a batch for a plan-wide problem.
/// Keep all diagnostics and transport failures local to the individual turn.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Error {
    Unauthorized,
    Throttled,
    Unavailable,
    InvalidInput,
    InferenceFailed,
}

pub struct Model {
    pub id: String,
    pub name: String,
    pub is_default: bool,
    pub default_effort: Option<String>,
    pub efforts: Vec<String>,
}

// The subscription catalog differs from the API-key model list. Consume the
// raw Responses stream ourselves so we can reject truncation and late errors.
// Share only the connection pool, never authorization or a replay policy.
fn request(access: &Access, body: Option<&Value>) -> Result<RequestBuilder, Error> {
    static HTTP: LazyLock<Result<Client, Error>> = LazyLock::new(|| {
        Client::builder()
            .https_only(true)
            .no_proxy()
            .connect_timeout(EXECUTION.provider_connect_seconds.seconds())
            .timeout(EXECUTION.chatgpt_turn_seconds.seconds())
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .build()
            .map_err(|_| Error::InferenceFailed)
    });
    let http = HTTP.as_ref().map_err(|&e| e)?;
    let base = match access {
        Access::Plan(_) => "https://api.openai.com/v1",
        Access::Codex { .. } => "https://chatgpt.com/backend-api/codex",
    };
    let mut request = match body {
        None => http
            .get(match access {
                Access::Plan(_) => format!("{base}/models"),
                Access::Codex { .. } => format!("{base}/models?client_version={CODEX_VERSION}"),
            })
            .timeout(EXECUTION.chatgpt_models_seconds.seconds())
            .header(ACCEPT, JSON)
            .header(CONTENT_TYPE, JSON),
        Some(body) => http
            .post(format!("{base}/responses"))
            .header(ACCEPT, EVENTS)
            .json(body),
    };
    if let Some(id) = access.account_id() {
        let mut account = HeaderValue::from_str(id).map_err(|_| Error::InferenceFailed)?;
        account.set_sensitive(true);
        request = request
            .header("chatgpt-account-id", account)
            .header("originator", "codex_cli_rs")
            .header("OpenAI-Beta", "responses=experimental")
            .header(USER_AGENT, format!("codex_cli_rs/{CODEX_VERSION}"));
    }
    Ok(request
        .header(CACHE_CONTROL, "no-store")
        .bearer_auth(access.token().expose_secret()))
}

fn echoes_access(value: &str, access: &Access) -> bool {
    value.contains(access.token().expose_secret())
        || access.account_id().is_some_and(|id| value.contains(id))
}

// Error bodies get a separate small budget. Never read arbitrary diagnostics
// to the end or log the whole envelope, even from a trusted provider.
async fn rejection(mut reply: Response, diagnostics: Diagnostics<'_>) {
    let result = tokio::time::timeout(Duration::from_millis(500), async {
        let mut bytes = Vec::new();
        while let Some(chunk) = reply
            .chunk()
            .await
            .map_err(|e| transport("error_body", e))?
        {
            if bytes.len() + chunk.len() > 16384 {
                tracing::warn!(reason = "size_limit", "provider error body too large");
                return Err(Error::InferenceFailed);
            }
            bytes.extend_from_slice(&chunk);
        }
        let value = serde_json::from_slice::<Value>(&bytes).map_err(parse_error)?;
        diagnostics.provider_error(&value);
        Ok(())
    })
    .await;
    if result.is_err() {
        tracing::warn!(reason = "timeout", "provider error body timed out");
    }
}

fn transport(stage: &'static str, error: reqwest::Error) -> Error {
    let reason = if error.is_timeout() {
        "timeout"
    } else if error.is_connect() {
        "connection"
    } else if error.is_body() {
        "body"
    } else {
        "transport"
    };
    tracing::warn!(stage, reason, "plan transport failed");
    Error::InferenceFailed
}

async fn consume(
    mut reply: Response,
    expected: &str,
    diagnostics: Diagnostics<'_>,
    mut feed: impl FnMut(&[u8]) -> Result<(), Error>,
) -> Result<(), Error> {
    let stage = if expected == EVENTS {
        "responses"
    } else {
        "models"
    };
    let status = reply.status();
    let content_type = ainigma_range_api::single(reply.headers(), CONTENT_TYPE.as_str());
    let mime = match content_type {
        Ok(Some(value)) => value
            .split(';')
            .next()
            .unwrap_or("")
            .trim()
            .to_ascii_lowercase(),
        Ok(None) => String::new(),
        Err(_) => "invalid".to_owned(),
    };
    // Never log arbitrary provider headers. The local turn ID correlates requests.
    let bytes = reply.content_length();
    if status != StatusCode::OK || mime != expected {
        tracing::warn!(
            stage,
            status = status.as_u16(),
            expected,
            content_type = match mime.as_str() {
                "" => "missing",
                JSON
                | EVENTS
                | "invalid"
                | "text/html"
                | "text/plain"
                | "application/problem+json"
                | "application/octet-stream"
                | "application/x-ndjson"
                | "text/json"
                | "application/xml" => mime.as_str(),
                _ => "other",
            },
            bytes,
            "unexpected provider response"
        );
    } else if expected == EVENTS {
        tracing::info!(
            stage,
            status = status.as_u16(),
            content_type = expected,
            bytes,
            "provider response"
        );
    }
    if status != StatusCode::OK {
        rejection(reply, diagnostics).await;
        return Err(match status {
            StatusCode::UNAUTHORIZED => Error::Unauthorized,
            StatusCode::TOO_MANY_REQUESTS => Error::Throttled,
            StatusCode::FORBIDDEN | StatusCode::SERVICE_UNAVAILABLE => Error::Unavailable,
            _ => Error::InferenceFailed,
        });
    }
    // Some intermediaries label a valid Responses stream as plain text
    // or JSON. Require a fully validated terminal reply in either format.
    if mime != expected
        && !(expected == EVENTS
            && matches!(
                mime.as_str(),
                JSON | "application/problem+json" | "text/plain" | "application/octet-stream" | ""
            ))
    {
        return Err(Error::InferenceFailed);
    }
    let too_large = || {
        tracing::warn!(stage, reason = "size_limit", "plan response rejected");
        Error::InferenceFailed
    };
    if reply.content_length().is_some_and(|n| n > MAX_BYTES as u64) {
        return Err(too_large());
    }
    let mut remaining = MAX_BYTES;
    while let Some(chunk) = reply.chunk().await.map_err(|err| transport(stage, err))? {
        remaining = remaining.checked_sub(chunk.len()).ok_or_else(too_large)?;
        feed(&chunk).inspect_err(|error| {
            tracing::warn!(
                stage,
                ?error,
                reason = "event_stream",
                "plan response rejected"
            )
        })?;
    }
    Ok(())
}

#[derive(Deserialize)]
struct Catalog<'a> {
    #[serde(borrow)]
    models: Vec<&'a RawValue>,
}

#[derive(Deserialize)]
struct Visibility {
    #[serde(default, deserialize_with = "crate::model::present")]
    visibility: Option<String>,
}

#[derive(Deserialize)]
struct Listed {
    slug: String,
    display_name: String,
    #[serde(default)]
    is_default: bool,
    default_reasoning_level: Option<String>,
    supported_reasoning_levels: Option<Vec<JsonObject<Level>>>,
}

#[derive(Deserialize)]
struct Level {
    effort: String,
}

fn object<'a, T: Deserialize<'a>>(json: &'a str) -> Result<T, Error> {
    serde_json::from_str::<JsonObject<T>>(json)
        .map(|value| value.0)
        .map_err(parse_error)
}

fn valid_effort(value: &str) -> bool {
    token(value, 32, b"_-")
}

fn catalog(bytes: &[u8], access: &Access) -> Result<Vec<Model>, Error> {
    let json = str::from_utf8(bytes).map_err(|_| Error::InferenceFailed)?;
    let entries: Catalog = object(json.strip_prefix('\u{feff}').unwrap_or(json))?;
    if entries.models.len() > 512 {
        return Err(Error::InferenceFailed);
    }
    let mut models = Vec::new();
    let mut ids = HashSet::new();
    let mut has_default = false;
    for entry in entries.models {
        let Visibility { visibility } = object(entry.get())?;
        if visibility.is_some_and(|v| v != "list") {
            continue;
        }
        let listed: Listed = object(entry.get())?;
        let efforts: Vec<_> = listed
            .supported_reasoning_levels
            .unwrap_or_default()
            .into_iter()
            .map(|level| level.0.effort)
            .collect();
        let mut distinct = HashSet::new();
        if models.len() >= 256
            || !token(&listed.slug, 64, b"._-")
            || !ids.insert(listed.slug.clone())
            || !valid_name(&listed.display_name)
            || echoes_access(&listed.slug, access)
            || echoes_access(&listed.display_name, access)
            || (listed.is_default && has_default)
            || efforts.len() > 16
            || efforts
                .iter()
                .any(|e| !valid_effort(e) || echoes_access(e, access) || !distinct.insert(e))
            || listed
                .default_reasoning_level
                .as_ref()
                .is_some_and(|level| {
                    !valid_effort(level) || (!efforts.is_empty() && !efforts.contains(level))
                })
        {
            return Err(Error::InferenceFailed);
        }
        has_default |= listed.is_default;
        models.push(Model {
            id: listed.slug,
            name: listed.display_name,
            is_default: listed.is_default,
            default_effort: listed
                .default_reasoning_level
                .filter(|_| !efforts.is_empty()),
            efforts,
        });
    }
    Ok(models)
}

pub async fn models(access: &Access) -> Result<Vec<Model>, Error> {
    let reply = request(access, None)?
        .send()
        .await
        .map_err(|err| transport("models", err))?;
    let mut bytes = Vec::new();
    consume(reply, JSON, Diagnostics { access, prompt: "" }, |chunk| {
        bytes.extend_from_slice(chunk);
        Ok(())
    })
    .await?;
    catalog(&bytes, access).inspect_err(|_| {
        tracing::warn!(
            stage = "models",
            reason = "invalid_catalog",
            "plan response rejected"
        )
    })
}

pub fn validate_selection(
    models: &[Model],
    model: &str,
    effort: Option<&str>,
) -> Result<(), Error> {
    if models.iter().any(|entry| {
        entry.id == model && effort.is_none_or(|value| entry.efforts.iter().any(|e| e == value))
    }) {
        Ok(())
    } else {
        Err(Error::InvalidInput)
    }
}

fn input(
    access: &Access,
    model: &str,
    effort: Option<&str>,
    prompt: &str,
    schema: Option<&Value>,
) -> Result<Value, Error> {
    if !token(model, 64, b"._-")
        || effort.is_some_and(|e| !valid_effort(e))
        || prompt.len() > 32768
        || prompt.trim().is_empty()
        || schema.is_some_and(|s| !s.is_object())
    {
        return Err(Error::InvalidInput);
    }
    let mut body = json!({
        "model": model,
        "input": [{"role": "user", "content": prompt}],
        "store": false,
        "stream": true,
        "tools": [],
    });
    if matches!(access, Access::Codex { .. }) {
        body["instructions"] = json!("Follow the request and its specified response format.");
        body["input"][0]["content"] = json!([{"type":"input_text","text":prompt}]);
    }
    if let Some(effort) = effort {
        body["reasoning"] = json!({"effort": effort});
    }
    if let Some(schema) = schema {
        body["text"] = json!({"format": {
            "type": "json_schema", "name": "decision", "schema": schema, "strict": true,
        }});
    }
    Ok(body)
}

fn chat_input(
    access: &Access,
    model: &str,
    effort: Option<&str>,
    messages: &[InferenceMessage],
    tools: &[InferenceTool],
) -> Result<Value, Error> {
    if !token(model, 64, b"._-") || effort.is_some_and(|e| !valid_effort(e)) {
        return Err(Error::InvalidInput);
    }
    // The chat contract has the same bounded conversation shape as the public
    // evaluation inference endpoint.
    crate::evaluation::EvaluationInference {
        run_id: uuid::Uuid::nil(),
        prompt: None,
        messages: Some(messages.to_vec()),
        tools: Some(tools.to_vec()),
    }
    .validate_plan()
    .map_err(|_| Error::InvalidInput)?;
    let codex = matches!(access, Access::Codex { .. });
    let mut instructions = Vec::new();
    let mut input = Vec::new();
    for message in messages {
        match message.role {
            InferenceRole::System => {
                instructions.push(message.content.as_deref().ok_or(Error::InvalidInput)?)
            }
            InferenceRole::User => {
                let text = message.content.as_deref().ok_or(Error::InvalidInput)?;
                input.push(if codex {
                    json!({"role":"user","content":[{"type":"input_text","text":text}]})
                } else {
                    json!({"role":"user","content":text})
                });
            }
            InferenceRole::Assistant => {
                if message.thinking.is_some() {
                    return Err(Error::InvalidInput);
                }
                for item in message.reasoning_items.iter().flatten() {
                    let mut reasoning = serde_json::Map::new();
                    if let Some(id) = &item.id {
                        reasoning.insert("id".into(), json!(id));
                    }
                    reasoning.insert("type".into(), json!("reasoning"));
                    reasoning.insert("summary".into(), json!([]));
                    reasoning.insert("encrypted_content".into(), json!(&item.encrypted_content));
                    input.push(Value::Object(reasoning));
                }
                if let Some(text) = message.content.as_deref() {
                    input.push(if codex {
                        json!({"role":"assistant","content":[{"type":"output_text","text":text}]})
                    } else {
                        json!({"role":"assistant","content":text})
                    });
                }
                for call in message.tool_calls.iter().flatten() {
                    input.push(json!({
                        "type":"function_call",
                        "call_id":call.id,
                        "name":call.name,
                        "arguments":call.arguments.to_string(),
                    }));
                }
            }
            InferenceRole::Tool => {
                let id = message.tool_call_id.as_deref().ok_or(Error::InvalidInput)?;
                let content = message.content.as_deref().ok_or(Error::InvalidInput)?;
                input.push(json!({
                    "type":"function_call_output",
                    "call_id":id,
                    "output":content,
                }));
            }
        }
    }
    let mut body = json!({
        "model": model,
        "input": input,
        "tools": tools.iter().map(|tool| json!({
            "type":"function",
            "name":tool.name,
            "description":tool.description,
            "parameters":tool.input_schema,
        })).collect::<Vec<_>>(),
        "store": false,
        "stream": true,
        "include": ["reasoning.encrypted_content"],
    });
    if !instructions.is_empty() || codex {
        body["instructions"] = json!(if instructions.is_empty() {
            "Follow the request and its specified response format.".to_owned()
        } else {
            instructions.join("\n\n")
        });
    }
    if let Some(effort) = effort {
        body["reasoning"] = json!({"effort": effort});
    }
    Ok(body)
}

/// Recheck the live catalog using the same account grant for every turn.
/// The caller supplies the decision schema and decodes the concrete decision.
pub async fn complete(
    access: &Access,
    model: &str,
    effort: Option<&str>,
    prompt: &str,
    schema: Option<&Value>,
) -> Result<Completion, Error> {
    tokio::time::timeout(EXECUTION.chatgpt_turn_seconds.seconds(), async {
        let body = input(access, model, effort, prompt, schema)?;

        validate_selection(&models(access).await?, model, effort).inspect_err(|_| {
            tracing::warn!(
                stage = "selection",
                reason = "model_or_effort_unavailable",
                "plan selection failed"
            )
        })?;
        let reply = request(access, Some(&body))?
            .send()
            .await
            .map_err(|err| transport("responses", err))?;
        let diagnostics = Diagnostics { access, prompt };
        let mut stream = stream::Stream::new(diagnostics);
        consume(reply, EVENTS, diagnostics, |chunk| stream.feed(chunk)).await?;
        stream
            .finish(model, effort, schema.is_some())
            .inspect_err(|_| {
                tracing::warn!(
                    stage = "responses",
                    reason = "invalid_completion",
                    "plan response rejected"
                )
            })
    })
    .await
    .map_err(|_| Error::InferenceFailed)?
}

/// One tool-capable Responses turn using the same account grant. Canonical
/// messages and MCP-shaped tool definitions are rechecked and translated to
/// Responses input items and function tools.
pub async fn complete_chat(
    access: &Access,
    model: &str,
    effort: Option<&str>,
    messages: &[InferenceMessage],
    tools: &[InferenceTool],
) -> Result<Completion, Error> {
    tokio::time::timeout(EXECUTION.chatgpt_turn_seconds.seconds(), async {
        let body = chat_input(access, model, effort, messages, tools)?;
        validate_selection(&models(access).await?, model, effort).inspect_err(|_| {
            tracing::warn!(
                stage = "selection",
                reason = "model_or_effort_unavailable",
                "plan selection failed"
            )
        })?;
        let reply = request(access, Some(&body))?
            .send()
            .await
            .map_err(|err| transport("responses", err))?;
        let diagnostics = Diagnostics { access, prompt: "" };
        let mut stream = stream::Stream::new(diagnostics);
        consume(reply, EVENTS, diagnostics, |chunk| stream.feed(chunk)).await?;
        let allowed: BTreeSet<&str> = tools.iter().map(|tool| tool.name.as_str()).collect();
        stream
            .finish_chat(model, effort, &allowed)
            .inspect_err(|_| {
                tracing::warn!(
                    stage = "responses",
                    reason = "invalid_completion",
                    "plan response rejected"
                )
            })
    })
    .await
    .map_err(|_| Error::InferenceFailed)?
}

#[cfg(test)]
mod tests;
