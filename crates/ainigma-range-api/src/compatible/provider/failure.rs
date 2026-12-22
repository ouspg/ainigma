use std::time::SystemTime;

use async_openai::error::OpenAIError;
use axum::http::{HeaderMap, StatusCode, header};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use utoipa::ToSchema;

use crate::{error::Error, model::JsonObject};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum ProviderError {
    ConnectionFailed,
    ConnectionLost,
    RequestTimeout,
    InvalidResponse,
    CompletionTruncated,
    ContentFiltered,
    ModelRefusal,
    CompletionError,
    InvalidToolCall,
    InvalidUsage,
    EmptyCompletion,
    CatalogTooLarge,
    ResponseTooLarge,
    TooManyModels,
    Redirect,
    BadRequest,
    InvalidServiceTier,
    AuthenticationRejected,
    InvalidApiKey,
    AccessDenied,
    PolicyViolation,
    ResourceNotFound,
    ModelNotFound,
    UnprocessableRequest,
    LimitReached,
    RateLimitExceeded,
    SlowDown,
    InsufficientQuota,
    CreditBalanceExhausted,
    OrganizationSpendLimitExceeded,
    ProjectSpendLimitExceeded,
    ApiKeySpendLimitExceeded,
    OrganizationUsageLimitExceeded,
    ServerIsOverloaded,
    ServerError,
    RequestRejected,
}

/// Local diagnostics never contain provider-supplied strings or field names.
#[derive(Debug)]
pub(crate) struct ReplyError {
    pub error: ProviderError,
    pub field: &'static str,
    pub expected: &'static str,
}

impl ProviderError {
    pub(crate) fn at(self, field: &'static str, expected: &'static str) -> ReplyError {
        ReplyError {
            error: self,
            field,
            expected,
        }
    }

    // An error in a successful response can follow billable generation. Use
    // the code for classification only, never as an HTTP status or retry hint.
    pub(crate) fn embedded(value: &Value) -> Self {
        let Ok(JsonObject(detail)) = JsonObject::<Detail>::deserialize(value) else {
            return Self::CompletionError;
        };
        let status = match detail.code {
            Some(Code::Number(status @ 400..=599)) => Some(status),
            _ => None,
        };
        match (detail.classify(status), detail.category()) {
            (Self::LimitReached | Self::CompletionError, Some("rate_limit_exceeded")) => {
                Self::RateLimitExceeded
            }
            (Self::ServerError | Self::CompletionError, Some("provider_overloaded")) => {
                Self::ServerIsOverloaded
            }
            (Self::RequestRejected, _) => Self::CompletionError,
            (error, _) => error,
        }
    }
}

/// A sanitized upstream failure, never an operator or agent authentication error.
#[derive(Clone, Copy, Debug, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ProviderFailure {
    pub error: ProviderError,
    /// Null when no upstream HTTP error status was received.
    #[schema(required = true, minimum = 300, maximum = 999)]
    pub provider_status: Option<u16>,
    /// Minimum wait for a confirmed temporary rejection. Absent means do not replay.
    #[serde(skip_serializing_if = "Option::is_none")]
    #[schema(nullable = false, minimum = 1, maximum = 4294967295_u32)]
    pub retry_after_seconds: Option<u32>,
}

// Only these fields can select locally authored messages. Never forward the
// provider's message, which can include credentials.
#[derive(Deserialize)]
struct Envelope {
    error: JsonObject<Detail>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Code {
    Name(String),
    Number(u16),
}

#[derive(Deserialize)]
struct Metadata {
    error_type: Option<String>,
}

#[derive(Default, Deserialize)]
struct Detail {
    code: Option<Code>,
    #[serde(rename = "type")]
    kind: Option<String>,
    param: Option<String>,
    metadata: Option<JsonObject<Metadata>>,
}

impl Detail {
    fn category(&self) -> Option<&str> {
        self.metadata.as_ref()?.0.error_type.as_deref()
    }

    // https://developers.openai.com/api/docs/guides/error-codes
    fn classify(&self, status: Option<u16>) -> ProviderError {
        use ProviderError::*;
        let code = match &self.code {
            Some(Code::Name(name)) => Some(name.as_str()),
            _ => None,
        };
        let kind = self.kind.as_deref();
        // OpenRouter disambiguates errors sharing an HTTP status here.
        // Do not infer permission to retry from metadata.
        match (status, self.category()) {
            (Some(400) | None, Some("max_tokens_exceeded")) => return CompletionTruncated,
            (Some(403) | None, Some("refusal")) => return ModelRefusal,
            (Some(403) | None, Some("content_policy_violation")) => return ContentFiltered,
            _ => {}
        }
        match status {
            Some(301 | 302 | 303 | 307 | 308) => Redirect,
            Some(400) | None
                if kind == Some("invalid_request_error")
                    && self.param.as_deref() == Some("service_tier") =>
            {
                InvalidServiceTier
            }
            Some(400) => BadRequest,
            Some(401) | None if code == Some("invalid_api_key") => InvalidApiKey,
            Some(401) => AuthenticationRejected,
            Some(402) => InsufficientQuota,
            Some(403) | None if code == Some("misalignment_policy_violation") => PolicyViolation,
            Some(403) => AccessDenied,
            Some(404) | None if code == Some("model_not_found") => ModelNotFound,
            Some(404) => ResourceNotFound,
            Some(422) => UnprocessableRequest,
            Some(503) | None if code == Some("server_is_overloaded") => ServerIsOverloaded,
            Some(429) | None => match code {
                Some("credit_balance_exhausted") => CreditBalanceExhausted,
                Some("organization_spend_limit_exceeded") => OrganizationSpendLimitExceeded,
                Some("project_spend_limit_exceeded") => ProjectSpendLimitExceeded,
                Some("api_key_spend_limit_exceeded") => ApiKeySpendLimitExceeded,
                Some("organization_usage_limit_exceeded") => OrganizationUsageLimitExceeded,
                Some("insufficient_quota") => InsufficientQuota,
                _ if kind == Some("insufficient_quota") => InsufficientQuota,
                Some("slow_down") => SlowDown,
                Some("rate_limit_exceeded") => RateLimitExceeded,
                None if self.code.is_none()
                    && matches!(kind, Some("rate_limit_error" | "rate_limit_exceeded")) =>
                {
                    RateLimitExceeded
                }
                _ if status.is_none() => CompletionError,
                _ => LimitReached,
            },
            Some(500..=599) => ServerError,
            _ => RequestRejected,
        }
    }
}

fn retry_seconds(headers: &HeaderMap) -> Option<u32> {
    let value = |name| headers.get(name)?.to_str().ok();
    let seconds = if let Some(ms) = value("retry-after-ms").and_then(|s| s.parse::<u64>().ok()) {
        ms.div_ceil(1000)
    } else {
        let raw = value(header::RETRY_AFTER.as_str())?;
        raw.parse::<u64>().ok().or_else(|| {
            let wait = httpdate::parse_http_date(raw)
                .ok()?
                .duration_since(SystemTime::now())
                .ok()?;
            Some(wait.as_secs() + u64::from(wait.subsec_nanos() > 0))
        })?
    };
    Some(u32::try_from(seconds.max(1)).unwrap_or(u32::MAX))
}

impl ProviderFailure {
    pub(super) fn http(status: StatusCode, headers: &HeaderMap, body: &[u8]) -> Self {
        let detail = serde_json::from_slice::<JsonObject<Envelope>>(body)
            .map(|envelope| envelope.0.error.0)
            .unwrap_or_default();
        let error = detail.classify(Some(status.as_u16()));
        // A bare 429 can be a billing failure. A gateway failure or timeout may
        // hide a completed, billable request. Neither is permission to replay.
        let temporary = matches!(
            error,
            ProviderError::RateLimitExceeded
                | ProviderError::SlowDown
                | ProviderError::ServerIsOverloaded
        ) && !headers
            .get_all("x-should-retry")
            .iter()
            .any(|v| v.as_bytes().eq_ignore_ascii_case(b"false"));
        Self {
            error,
            provider_status: Some(status.as_u16()),
            retry_after_seconds: temporary.then(|| retry_seconds(headers).unwrap_or(2)),
        }
    }

    pub(super) fn transport(error: &reqwest::Error) -> Self {
        if error.is_timeout() {
            Self::new(ProviderError::RequestTimeout)
        } else if error.is_connect() {
            Self::new(ProviderError::ConnectionFailed)
        } else {
            Self::new(ProviderError::ConnectionLost)
        }
    }

    pub(super) fn new(error: ProviderError) -> Self {
        Self {
            error,
            provider_status: None,
            retry_after_seconds: None,
        }
    }

    pub(super) fn invalid_response() -> Error {
        Error::Provider(Self::new(ProviderError::InvalidResponse))
    }

    pub(super) fn sdk_error(self) -> OpenAIError {
        OpenAIError::Boxed(Box::new(self))
    }
}

impl std::fmt::Display for ProviderFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "provider failure: {:?}", self.error)
    }
}

impl std::error::Error for ProviderFailure {}
