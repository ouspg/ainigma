use std::{
    collections::{BTreeMap, BTreeSet},
    time::Duration,
};

use async_openai::{
    Client,
    config::{Config, OpenAIConfig},
    error::OpenAIError,
    middleware::HttpRequestFactory,
};
use axum::http::{Response, StatusCode, header::AUTHORIZATION};
use reqwest::Url;
use secrecy::ExposeSecret;
use serde::{Deserialize, Serialize};
use serde_json::json;
use tracing::instrument::WithSubscriber;
use utoipa::ToSchema;

use crate::{
    catalog::{token, valid_model_id},
    error::Error,
    model::{JsonObject, MAX_SAFE_INTEGER},
};

pub(super) struct Profile {
    http: reqwest::Client,
    base: String,
    efforts: BTreeMap<String, Vec<String>>,
}

// Constructed for one request from the current encrypted Vault entry.
pub(super) struct Authorized {
    client: Client<OpenAIConfig>,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Completion {
    #[schema(min_length = 1, max_length = 16384)]
    pub text: String,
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

fn valid_base(base: &str) -> bool {
    let Ok(url) = Url::parse(base) else {
        return false;
    };
    let local = matches!(url.host_str(), Some("127.0.0.1" | "[::1]"));
    // Compare the entire string to exclude credentials, query, fragments,
    // implicit normalization, and alternate spellings of loopback addresses.
    let path = if url.path() == "/" { "" } else { url.path() };
    base.len() <= 512
        && (url.scheme() == "https" || url.scheme() == "http" && local && url.port().is_some())
        && url.port() != Some(0)
        && path.split('/').skip(1).all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
        })
        && base == format!("{}{path}", url.origin().ascii_serialization())
}

// Replace the SDK retry service. Never replay a billable request. Cap both
// declared and chunked responses before the SDK collects their bodies.
async fn transport(
    http: reqwest::Client,
    factory: HttpRequestFactory,
) -> Result<reqwest::Response, OpenAIError> {
    const MAX_BYTES: usize = 512 * 1024;
    let mut request = factory.build().await?;
    if let Some(value) = request.headers_mut().get_mut(AUTHORIZATION) {
        value.set_sensitive(true);
    }
    let mut reply = http.execute(request).await?.error_for_status()?;
    if !reply.status().is_success() || reply.content_length().is_some_and(|n| n > MAX_BYTES as u64)
    {
        return Err(OpenAIError::InvalidArgument(
            "invalid provider reply".into(),
        ));
    }
    let mut body = Vec::new();
    while let Some(chunk) = reply.chunk().await? {
        if chunk.len() > MAX_BYTES - body.len() {
            return Err(OpenAIError::InvalidArgument(
                "oversize provider reply".into(),
            ));
        }
        body.extend_from_slice(&chunk);
    }
    Ok(Response::new(body).into())
}

async fn call<T>(future: impl Future<Output = Result<T, OpenAIError>>) -> Result<T, Error> {
    // The SDK includes raw response bodies in deserialization diagnostics.
    // Suppress its spans for this future, and map errors without formatting them.
    match future.with_subscriber(tracing::Dispatch::none()).await {
        Ok(result) => Ok(result),
        Err(OpenAIError::Reqwest(e)) if e.status() == Some(StatusCode::TOO_MANY_REQUESTS) => {
            Err(Error::Throttled)
        }
        Err(_) => Err(Error::Unavailable),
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
    content: String,
}

#[derive(Default, Deserialize)]
struct Usage {
    prompt_tokens: Option<u64>,
    completion_tokens: Option<u64>,
    prompt_tokens_details: Option<JsonObject<PromptDetails>>,
    completion_tokens_details: Option<JsonObject<CompletionDetails>>,
}

#[derive(Deserialize)]
struct PromptDetails {
    cached_tokens: Option<u64>,
}

#[derive(Deserialize)]
struct CompletionDetails {
    reasoning_tokens: Option<u64>,
}

pub(super) fn validate_key(key: &str) -> Result<(), Error> {
    if !(1..=4096).contains(&key.len()) || !key.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

impl Profile {
    pub fn new(base: String, efforts: BTreeMap<String, Vec<String>>) -> Result<Self, Error> {
        if !valid_base(&base)
            || efforts.len() > 256
            || !efforts.iter().all(|(id, values)| {
                let mut seen = BTreeSet::new();
                valid_model_id(id)
                    && values.len() <= 16
                    && values.iter().all(|v| token(v, 32, b"_-") && seen.insert(v))
            })
        {
            return Err(Error::InvalidInput);
        }
        let http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(3))
            .timeout(Duration::from_secs(11))
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .no_proxy()
            .build()
            .map_err(|_| Error::Unavailable)?;
        Ok(Self {
            http,
            base,
            efforts,
        })
    }

    pub fn authorize(&self, key: String) -> Result<Authorized, Error> {
        validate_key(&key)?;
        let http = self.http.clone();
        // Override every ambient OPENAI_* setting, including tenant headers.
        let config = OpenAIConfig::new()
            .with_api_base(self.base.clone())
            .with_api_key(key)
            .with_org_id("")
            .with_project_id("");
        let client = Client::build(http.clone(), config).with_http_service(tower::service_fn(
            move |request| transport(http.clone(), request),
        ));
        Ok(Authorized { client })
    }

    pub fn base_url(&self) -> &str {
        &self.base
    }

    pub fn efforts(&self, model: &str) -> &[String] {
        self.efforts.get(model).map_or(&[], Vec::as_slice)
    }

    pub fn valid_models(models: &[String]) -> bool {
        let mut ids = BTreeSet::new();
        models.len() <= 256 && models.iter().all(|id| valid_model_id(id) && ids.insert(id))
    }
}

impl Authorized {
    fn echoes_key(&self, value: &str) -> bool {
        value.contains(self.client.config().api_key().expose_secret())
    }

    fn echoes_completion_key(&self, content: &str) -> bool {
        // Chat decodes a JSON object's text before displaying it. Check the
        // same string after unescaping as well as the raw completion.
        self.echoes_key(content)
            || content.contains('\\')
                && serde_json::from_str::<serde_json::Value>(content).is_ok_and(|reply| {
                    reply
                        .get("text")
                        .and_then(|text| text.as_str())
                        .is_some_and(|text| self.echoes_key(text))
                })
    }

    pub async fn discover(&self) -> Result<Vec<String>, Error> {
        let JsonObject(list): JsonObject<Models> = call(self.client.models().list_byot()).await?;
        let mut ids: Vec<_> = list.data.into_iter().map(|m| m.0.id).collect();
        if !Profile::valid_models(&ids) || ids.iter().any(|id| self.echoes_key(id)) {
            return Err(Error::Unavailable);
        }
        ids.sort_unstable();
        Ok(ids)
    }

    pub async fn complete(
        &self,
        model: &str,
        prompt: &str,
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let mut request = json!({
            "model": model,
            "messages": [{ "role": "user", "content": prompt }],
            "stream": false,
            "max_completion_tokens": 2048
        });
        if let Some(value) = effort {
            request["reasoning_effort"] = value.into();
        }
        let JsonObject(reply): JsonObject<Reply> =
            call(self.client.chat().create_byot(request)).await?;
        let [JsonObject(choice)] = reply.choices;
        let JsonObject(message) = choice.message;
        let usage = reply.usage.map(|u| u.0).unwrap_or_default();
        let input_tokens = usage.prompt_tokens;
        let output_tokens = usage.completion_tokens;
        let cache_read_tokens = usage.prompt_tokens_details.and_then(|d| d.0.cached_tokens);
        let reasoning_tokens = usage
            .completion_tokens_details
            .and_then(|d| d.0.reasoning_tokens);
        if message
            .role
            .as_deref()
            .is_some_and(|role| role != "assistant")
            || choice
                .finish_reason
                .as_deref()
                .is_some_and(|reason| reason != "stop")
            || message.content.len() > 16384
            || message.content.trim().is_empty()
            || self.echoes_completion_key(&message.content)
        {
            return Err(Error::Unavailable);
        }
        let response = Completion {
            text: message.content,
            input_tokens,
            output_tokens,
            cache_read_tokens,
            cache_write_tokens: None,
            reasoning_tokens,
        };
        response
            .valid_usage()
            .then_some(response)
            .ok_or(Error::Unavailable)
    }
}
