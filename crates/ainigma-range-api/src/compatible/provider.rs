mod diagnostic;
mod endpoint;
mod failure;
#[cfg(test)]
mod tests;

use std::{borrow::Cow, collections::BTreeSet, time::Instant};

use async_openai::{
    Client,
    config::{Config, OPENAI_ORGANIZATION_HEADER, OPENAI_PROJECT_HEADER},
    error::OpenAIError,
    middleware::HttpRequestFactory,
};
use axum::http::{HeaderMap, HeaderName, HeaderValue, Method, Response, header::AUTHORIZATION};
pub use diagnostic::{OperatorProviderFailure, ProviderDiagnostic};
pub use failure::ProviderFailure;
pub(crate) use failure::{ProviderError, ReplyError};
use secrecy::{ExposeSecret, SecretString};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tracing::instrument::WithSubscriber;
use utoipa::ToSchema;

use super::{ConnectionSettings, Credential, MAX_MODELS, ModelDefaults};
use crate::{
    catalog::valid_model_id,
    error::Error,
    model::{JsonObject, MAX_SAFE_INTEGER},
    tool_calling::{
        InferenceMessage, InferenceReasoningItem, InferenceTool, InferenceToolCall,
        MAX_PROVIDER_COMPLETION_BYTES, ReplyMode, ToolCallingCodec, ToolCallingMode, ToolChatReply,
        codec,
    },
};

// Constructed for one request using only the selected endpoint's configuration.
pub(super) struct Authorized {
    client: Client<ProviderConfig>,
}

// OpenAIConfig reads ambient OPENAI_* credentials and always sends a bearer
// header. The SDK's Config trait still requires a secret for keyless endpoints.
struct ProviderConfig {
    base: String,
    key: SecretString,
    headers: HeaderMap,
}

impl Config for ProviderConfig {
    fn headers(&self) -> HeaderMap {
        let mut headers = self.headers.clone();
        let key = self.key.expose_secret();
        if !key.is_empty() {
            let mut bearer = HeaderValue::from_str(&format!("Bearer {key}"))
                .expect("validated visible ASCII provider key");
            bearer.set_sensitive(true);
            headers.insert(AUTHORIZATION, bearer);
        }
        headers
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base)
    }

    fn query(&self) -> Vec<(&str, &str)> {
        Vec::new()
    }

    fn api_base(&self) -> &str {
        &self.base
    }

    fn api_key(&self) -> &SecretString {
        &self.key
    }
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Completion {
    #[schema(min_length = 0, max_length = 32768)]
    pub text: String,
    #[schema(nullable = false, max_length = 262144)]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thinking: Option<String>,
    // Only the private plan protocol returns opaque encrypted Responses
    // reasoning items for stateless multi-turn replay.
    #[serde(skip)]
    pub reasoning_items: Option<Vec<InferenceReasoningItem>>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    pub input_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    pub output_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    pub cache_read_tokens: Option<u64>,
    // Only the private plan protocol reports cache writes. Keep the public
    // compatible-endpoint response and its OpenAPI schema unchanged.
    #[serde(skip)]
    pub cache_write_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    pub reasoning_tokens: Option<u64>,
    /// Tool calls requested by the model. MCP-style name and object arguments.
    #[schema(nullable = false, max_items = 32)]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_calls: Option<Vec<InferenceToolCall>>,
}

impl Completion {
    pub fn valid_usage(&self) -> bool {
        self.validate_usage().is_ok()
    }

    fn validate_usage(&self) -> Result<(), ReplyError> {
        use ProviderError::InvalidUsage;
        for (field, value) in [
            ("prompt_tokens", self.input_tokens),
            ("completion_tokens", self.output_tokens),
            ("cached_tokens", self.cache_read_tokens),
            ("cache_write_tokens", self.cache_write_tokens),
            ("reasoning_tokens", self.reasoning_tokens),
        ] {
            if value.is_some_and(|n| n > MAX_SAFE_INTEGER) {
                return Err(InvalidUsage.at(field, "safe integer"));
            }
        }
        if self.input_tokens.is_some_and(|total| {
            self.cache_read_tokens.unwrap_or(0) + self.cache_write_tokens.unwrap_or(0) > total
        }) {
            return Err(InvalidUsage.at(
                "prompt_tokens_details",
                "cache reads and writes within prompt_tokens",
            ));
        }
        if self
            .reasoning_tokens
            .zip(self.output_tokens)
            .is_some_and(|(reasoning, total)| reasoning > total)
        {
            return Err(InvalidUsage.at("reasoning_tokens", "at most completion_tokens"));
        }
        Ok(())
    }
}

// Replace the SDK retry service. Never replay a billable request. Cap both
// declared and chunked responses before the SDK collects their bodies.
async fn transport(
    http: reqwest::Client,
    factory: HttpRequestFactory,
) -> Result<reqwest::Response, OpenAIError> {
    let request = factory.build().await?;
    let discovery = request.method() == Method::GET && request.url().path().ends_with("/models");
    let sent = request.headers().clone();
    let mut reply = http.execute(request).await?;
    let status = reply.status();
    // Catalogs include verbose pricing and capability metadata; completions can
    // carry long reasoning traces. Keep error bodies tightly bounded.
    let (limit, oversize) = if discovery && status.is_success() {
        (4 * 1024 * 1024, ProviderError::CatalogTooLarge)
    } else if status.is_success() {
        (
            MAX_PROVIDER_COMPLETION_BYTES,
            ProviderError::ResponseTooLarge,
        )
    } else {
        (512 * 1024, ProviderError::ResponseTooLarge)
    };
    let body = bounded_body(&mut reply, limit, oversize).await;
    if !status.is_success() {
        // A missing, oversized or interrupted error body must not erase a
        // known HTTP rejection or expose SDK parsing diagnostics.
        let detail = body.as_deref().ok().and_then(failure::http_error);
        let mut failure = ProviderFailure::from_error(status, reply.headers(), detail.as_ref());
        failure.diagnostic = detail
            .as_ref()
            .and_then(|value| ProviderDiagnostic::upstream(value, &sent));
        return Err(failure.sdk_error());
    }
    Ok(Response::new(body?).into())
}

async fn bounded_body(
    reply: &mut reqwest::Response,
    limit: usize,
    oversize: ProviderError,
) -> Result<Vec<u8>, OpenAIError> {
    if reply.content_length().is_some_and(|n| n > limit as u64) {
        return Err(ProviderFailure::new(oversize).sdk_error());
    }
    let mut body = Vec::new();
    while let Some(chunk) = reply.chunk().await? {
        if chunk.len() > limit - body.len() {
            return Err(ProviderFailure::new(oversize).sdk_error());
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

async fn call<T>(future: impl Future<Output = Result<T, OpenAIError>>) -> Result<T, Error> {
    let started = Instant::now();
    // The SDK includes raw response bodies in deserialization diagnostics.
    // Suppress its spans for this future, and map errors without formatting them.
    let failure = match future.with_subscriber(tracing::Dispatch::none()).await {
        Ok(result) => return Ok(result),
        Err(OpenAIError::Boxed(error)) => match error.downcast::<ProviderFailure>() {
            Ok(failure) => *failure,
            Err(_) => return Err(Error::Internal),
        },
        Err(OpenAIError::Reqwest(error)) => ProviderFailure::transport(&error, started.elapsed()),
        Err(OpenAIError::JSONDeserialize(error, _)) => {
            let mut issue =
                ProviderError::InvalidResponse.at("response", "JSON object matching the endpoint");
            issue.received = Some(Cow::Borrowed(match error.classify() {
                serde_json::error::Category::Eof => "empty or incomplete JSON",
                serde_json::error::Category::Syntax => "malformed JSON",
                serde_json::error::Category::Data => "unexpected JSON structure",
                serde_json::error::Category::Io => "unreadable response",
            }));
            ProviderFailure::validation(issue)
        }
        Err(_) => ProviderFailure::new(ProviderError::InvalidResponse),
    };
    tracing::warn!(
        reason = ?failure.error,
        status = failure.provider_status,
        elapsed_ms = started.elapsed().as_millis() as u64,
        "provider request failed"
    );
    Err(Error::Provider(failure))
}

#[derive(Deserialize)]
struct Models {
    #[serde(default)]
    error: Value,
    data: Option<Vec<JsonObject<Model>>>,
}

#[derive(Deserialize)]
struct Model {
    id: String,
}

fn completion(decoded: ToolChatReply, usage: &Value) -> Result<Completion, ReplyError> {
    use ProviderError::InvalidUsage;
    // Missing and null counts remain unknown. Reject wrong types even when
    // their parent object contains no other recognized fields.
    let object = |field, value: &Value| {
        if value.is_null() || value.is_object() {
            Ok(())
        } else {
            Err(InvalidUsage.at(field, "object or null").received(value))
        }
    };
    let count = |parent: &Value, field: &'static str| {
        let value = &parent[field];
        if value.is_null() {
            Ok(None)
        } else {
            value.as_u64().map(Some).ok_or_else(|| {
                InvalidUsage
                    .at(field, "nonnegative integer or null")
                    .received(value)
            })
        }
    };
    object("usage", usage)?;
    let prompt = &usage["prompt_tokens_details"];
    let output = &usage["completion_tokens_details"];
    object("prompt_tokens_details", prompt)?;
    object("completion_tokens_details", output)?;
    let response = Completion {
        text: decoded.text,
        thinking: decoded.thinking,
        reasoning_items: None,
        tool_calls: decoded.tool_calls,
        input_tokens: count(usage, "prompt_tokens")?,
        output_tokens: count(usage, "completion_tokens")?,
        cache_read_tokens: count(prompt, "cached_tokens")?,
        cache_write_tokens: count(prompt, "cache_write_tokens")?,
        reasoning_tokens: count(output, "reasoning_tokens")?,
    };
    response.validate_usage()?;
    Ok(response)
}

pub(super) fn validate_key(key: &str) -> Result<(), Error> {
    if !(1..=4096).contains(&key.len()) || !key.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(Error::InvalidProviderKey);
    }
    Ok(())
}

pub(super) fn valid_models(models: &[String]) -> bool {
    let mut ids = BTreeSet::new();
    models.len() <= MAX_MODELS && models.iter().all(|id| valid_model_id(id) && ids.insert(id))
}

// Short metadata such as an API version can occur inside an unrelated model
// identifier. Still reject standalone echoes and every credential substring.
fn echoes_header(text: &str, name: &str, value: &str) -> bool {
    if value.len() >= 8
        || [
            "auth",
            "key",
            "token",
            "secret",
            "signature",
            "password",
            "credential",
            "bearer",
        ]
        .iter()
        .any(|part| name.contains(part))
    {
        return text.contains(value);
    }
    let word = |b: &u8| b.is_ascii_alphanumeric() || *b == b'_';
    text.match_indices(value).any(|(start, _)| {
        !text.as_bytes()[..start].last().is_some_and(word)
            && !text.as_bytes().get(start + value.len()).is_some_and(word)
    })
}

impl Authorized {
    pub fn new(
        connection: &ConnectionSettings,
        credential: &Credential,
        allow_dev_endpoints: bool,
    ) -> Result<Self, Error> {
        let http = endpoint::client(&credential.base_url, allow_dev_endpoints)?;
        let mut headers = HeaderMap::new();
        for (name, value) in [
            (OPENAI_ORGANIZATION_HEADER, &connection.org_id),
            (OPENAI_PROJECT_HEADER, &connection.project_id),
        ] {
            if let Some(id) = value {
                headers.insert(
                    name,
                    HeaderValue::from_str(id).map_err(|_| Error::InvalidInput)?,
                );
            }
        }
        for (name, value) in &credential.headers {
            let name =
                HeaderName::from_lowercase(name.as_bytes()).map_err(|_| Error::InvalidInput)?;
            let mut value = HeaderValue::from_str(value).map_err(|_| Error::InvalidInput)?;
            value.set_sensitive(true);
            headers.insert(name, value);
        }
        let config = ProviderConfig {
            base: credential.base_url.clone(),
            key: credential.api_key.clone().unwrap_or_default().into(),
            headers,
        };
        let client = Client::build(http.clone(), config).with_http_service(tower::service_fn(
            move |request| transport(http.clone(), request),
        ));
        Ok(Self { client })
    }

    fn echoes_credential(&self, value: &str) -> bool {
        let config = self.client.config();
        let key = config.api_key().expose_secret();
        (!key.is_empty() && value.contains(key))
            || config.headers.iter().any(|(name, header)| {
                header.is_sensitive()
                    && header
                        .to_str()
                        .is_ok_and(|secret| echoes_header(value, name.as_str(), secret))
            })
    }

    fn echoes_completion_credential(&self, content: &str) -> bool {
        // Chat decodes a JSON object's text before displaying it. Check the
        // same string after unescaping as well as the raw completion.
        self.echoes_credential(content)
            || content.contains('\\')
                && serde_json::from_str::<serde_json::Value>(content).is_ok_and(|reply| {
                    reply
                        .get("text")
                        .and_then(|text| text.as_str())
                        .is_some_and(|text| self.echoes_credential(text))
                })
    }

    pub async fn discover(&self) -> Result<Vec<String>, Error> {
        let JsonObject(list): JsonObject<Models> = call(self.client.models().list_byot()).await?;
        if !list.error.is_null() {
            let mut failure = ProviderFailure::new(ProviderError::embedded(&list.error));
            failure.diagnostic =
                ProviderDiagnostic::upstream(&list.error, &self.client.config().headers());
            return Err(Error::Provider(failure));
        }
        let data = list.data.ok_or_else(|| {
            Error::Provider(ProviderFailure::validation(
                ProviderError::InvalidResponse.at("data", "array of model objects"),
            ))
        })?;
        let mut ids: Vec<_> = data.into_iter().map(|m| m.0.id).collect();
        if ids.len() > MAX_MODELS {
            return Err(Error::Provider(ProviderFailure::new(
                ProviderError::TooManyModels,
            )));
        }
        if !valid_models(&ids) || ids.iter().any(|id| self.echoes_credential(id)) {
            return Err(Error::Provider(ProviderFailure::validation(
                ProviderError::InvalidResponse
                    .at("data[].id", "unique, valid model IDs without credentials"),
            )));
        }
        ids.sort_unstable();
        Ok(ids)
    }

    pub async fn complete(
        &self,
        model: &str,
        prompt: &str,
        defaults: &ModelDefaults,
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let mut request =
            serde_json::to_value(defaults.request(effort)).map_err(|_| Error::Internal)?;
        request["model"] = model.into();
        request["messages"] = json!([{ "role": "user", "content": prompt }]);
        request["stream"] = false.into();
        self.send_completion(
            request,
            codec(ToolCallingMode::OpenAiChat)?,
            ReplyMode::Plain,
        )
        .await
    }

    /// Tool-capable completion using standard structured tool calls. The
    /// runner supplies MCP-style definitions; provider responses are bounded,
    /// validated against those definitions and converted to the private API
    /// shape without ever exposing credentials or raw provider data.
    pub async fn complete_chat(
        &self,
        mode: ToolCallingMode,
        model: &str,
        messages: &[InferenceMessage],
        tools: &[InferenceTool],
        defaults: &ModelDefaults,
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let selected = codec(mode)?;
        let mut request =
            serde_json::to_value(defaults.request(effort)).map_err(|_| Error::Internal)?;
        request["model"] = model.into();
        request["stream"] = false.into();
        selected.encode_request(&mut request, messages, tools)?;
        self.send_completion(request, selected, ReplyMode::Chat(tools))
            .await
    }

    async fn send_completion(
        &self,
        request: Value,
        selected: &dyn ToolCallingCodec,
        mode: ReplyMode<'_>,
    ) -> Result<Completion, Error> {
        let JsonObject(reply): JsonObject<Value> =
            call(self.client.chat().create_byot(request)).await?;
        let usage = &reply["usage"];
        selected.decode_response(
            &reply,
            mode,
            &|value| self.echoes_completion_credential(value),
            &|value| self.echoes_credential(value),
        )
        .and_then(|decoded| completion(decoded, usage))
        .map_err(|issue| {
            // Record only local labels and numeric counters. The SDK error,
            // message, tool arguments and provider metadata are untrusted.
            tracing::warn!(
                reason = ?issue.error,
                field = issue.field,
                expected = issue.expected,
                received = issue.received.as_deref(),
                prompt_tokens = usage["prompt_tokens"].as_u64(),
                completion_tokens = usage["completion_tokens"].as_u64(),
                reasoning_tokens = usage["completion_tokens_details"]["reasoning_tokens"].as_u64(),
                "provider completion rejected"
            );
            let mut failure = ProviderFailure::new(issue.error);
            failure.diagnostic = Some(ProviderDiagnostic::completion(
                &issue,
                &reply,
                &self.client.config().headers(),
            ));
            Error::Provider(failure)
        })
    }
}
