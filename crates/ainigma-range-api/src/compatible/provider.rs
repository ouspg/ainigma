mod endpoint;
mod failure;
#[cfg(test)]
mod tests;

use std::collections::BTreeSet;

use async_openai::{
    Client,
    config::{Config, OPENAI_ORGANIZATION_HEADER, OPENAI_PROJECT_HEADER},
    error::OpenAIError,
    middleware::HttpRequestFactory,
};
use axum::http::{HeaderMap, HeaderName, HeaderValue, Method, Response, header::AUTHORIZATION};
use failure::ProviderError;
pub use failure::ProviderFailure;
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
    tool_calling::{InferenceMessage, InferenceTool, InferenceToolCall, ToolCallingMode, codec},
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
    #[schema(min_length = 0, max_length = 16384)]
    pub text: String,
    #[schema(nullable = false, max_length = 32768)]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thinking: Option<String>,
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
    #[schema(nullable = false, max_items = 8)]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_calls: Option<Vec<InferenceToolCall>>,
}

impl Completion {
    pub fn valid_usage(&self) -> bool {
        [
            self.input_tokens,
            self.output_tokens,
            self.cache_read_tokens,
            self.cache_write_tokens,
            self.reasoning_tokens,
        ]
        .into_iter()
        .flatten()
        .all(|n| n <= MAX_SAFE_INTEGER)
            && self.input_tokens.is_none_or(|total| {
                self.cache_read_tokens.unwrap_or(0) + self.cache_write_tokens.unwrap_or(0) <= total
            })
            && self
                .reasoning_tokens
                .zip(self.output_tokens)
                .is_none_or(|(reasoning, total)| reasoning <= total)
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
    let mut reply = http.execute(request).await?;
    let status = reply.status();
    // Catalogs include verbose pricing and capability metadata. Keep the
    // smaller bound for all errors and all completion responses.
    let (limit, oversize) = if discovery && status.is_success() {
        (4 * 1024 * 1024, ProviderError::CatalogTooLarge)
    } else {
        (512 * 1024, ProviderError::ResponseTooLarge)
    };
    let body = bounded_body(&mut reply, limit, oversize).await;
    if !status.is_success() {
        // A missing, oversized or interrupted error body must not erase a
        // known HTTP rejection or expose SDK parsing diagnostics.
        return Err(ProviderFailure::http(
            status,
            reply.headers(),
            body.as_deref().unwrap_or_default(),
        )
        .sdk_error());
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
    // The SDK includes raw response bodies in deserialization diagnostics.
    // Suppress its spans for this future, and map errors without formatting them.
    match future.with_subscriber(tracing::Dispatch::none()).await {
        Ok(result) => Ok(result),
        Err(OpenAIError::Boxed(error)) => match error.downcast::<ProviderFailure>() {
            Ok(failure) => Err(Error::Provider(*failure)),
            Err(_) => Err(Error::Internal),
        },
        Err(OpenAIError::Reqwest(error)) => {
            Err(Error::Provider(ProviderFailure::transport(&error)))
        }
        Err(_) => Err(ProviderFailure::invalid_response()),
    }
}

#[derive(Deserialize)]
struct Models {
    data: Vec<JsonObject<Model>>,
}

#[derive(Deserialize)]
struct Model {
    id: String,
}

#[derive(Deserialize)]
struct Reply {
    choices: [JsonObject<Choice>; 1],
    usage: Option<JsonObject<Usage>>,
}

#[derive(Deserialize)]
struct Choice {
    message: JsonObject<Message>,
    finish_reason: Option<String>,
}

#[derive(Deserialize)]
struct Message {
    role: Option<String>,
    #[serde(default)]
    content: Option<String>,
    #[serde(default)]
    tool_calls: Option<Vec<JsonObject<Value>>>,
}

#[derive(Default, Deserialize)]
struct Usage {
    prompt_tokens: Option<u64>,
    completion_tokens: Option<u64>,
    prompt_tokens_details: Option<JsonObject<PromptDetails>>,
    completion_tokens_details: Option<JsonObject<CompletionDetails>>,
}

#[derive(Default, Deserialize)]
struct PromptDetails {
    cached_tokens: Option<u64>,
    cache_write_tokens: Option<u64>,
}

#[derive(Deserialize)]
struct CompletionDetails {
    reasoning_tokens: Option<u64>,
}

fn completion(
    text: String,
    thinking: Option<String>,
    tool_calls: Option<Vec<InferenceToolCall>>,
    usage: Option<JsonObject<Usage>>,
) -> Result<Completion, Error> {
    let usage = usage.map(|u| u.0).unwrap_or_default();
    let prompt = usage.prompt_tokens_details.map(|d| d.0).unwrap_or_default();
    let response = Completion {
        text,
        thinking,
        tool_calls,
        input_tokens: usage.prompt_tokens,
        output_tokens: usage.completion_tokens,
        cache_read_tokens: prompt.cached_tokens,
        cache_write_tokens: prompt.cache_write_tokens,
        reasoning_tokens: usage
            .completion_tokens_details
            .and_then(|d| d.0.reasoning_tokens),
    };
    response
        .valid_usage()
        .then_some(response)
        .ok_or_else(ProviderFailure::invalid_response)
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
        let mut ids: Vec<_> = list.data.into_iter().map(|m| m.0.id).collect();
        if ids.len() > MAX_MODELS {
            return Err(Error::Provider(ProviderFailure::new(
                ProviderError::TooManyModels,
            )));
        }
        if !valid_models(&ids) || ids.iter().any(|id| self.echoes_credential(id)) {
            return Err(ProviderFailure::invalid_response());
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
        let JsonObject(reply): JsonObject<Reply> =
            call(self.client.chat().create_byot(request)).await?;
        let usage = reply.usage;
        let [JsonObject(choice)] = reply.choices;
        let JsonObject(message) = choice.message;
        let content = message.content.unwrap_or_default();
        if message
            .role
            .as_deref()
            .is_some_and(|role| role != "assistant")
            || message.tool_calls.is_some_and(|calls| !calls.is_empty())
            || choice
                .finish_reason
                .as_deref()
                .is_some_and(|reason| reason != "stop")
            || content.len() > 16384
            || content.trim().is_empty()
            || self.echoes_completion_credential(&content)
        {
            return Err(ProviderFailure::invalid_response());
        }
        completion(content, None, None, usage)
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
        let JsonObject(reply): JsonObject<Value> =
            call(self.client.chat().create_byot(request)).await?;
        let usage = match reply.get("usage") {
            None | Some(Value::Null) => None,
            Some(value) => Some(
                serde_json::from_value::<JsonObject<Usage>>(value.clone())
                    .map_err(|_| ProviderFailure::invalid_response())?,
            ),
        };
        let allowed: BTreeSet<&str> = tools.iter().map(|tool| tool.name.as_str()).collect();
        let decoded = selected
            .decode_response(
                &reply,
                &allowed,
                &|value| self.echoes_completion_credential(value),
                &|value| self.echoes_credential(value),
            )
            .map_err(|_| ProviderFailure::invalid_response())?;
        completion(decoded.text, decoded.thinking, decoded.tool_calls, usage)
    }
}
