use std::{
    borrow::Cow,
    time::{Duration, SystemTime},
};

use async_openai::error::OpenAIError;
use axum::http::{HeaderMap, StatusCode, header};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use utoipa::ToSchema;

use super::ProviderDiagnostic;
use crate::model::JsonObject;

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
    TooManyToolCalls,
    InvalidUsage,
    EmptyCompletion,
    CatalogTooLarge,
    ResponseTooLarge,
    TooManyModels,
    Redirect,
    BadRequest,
    ContextLengthExceeded,
    UnsupportedParameter,
    UnsupportedValue,
    InvalidValue,
    MissingRequiredParameter,
    InvalidServiceTier,
    AuthenticationRejected,
    InvalidApiKey,
    AccessDenied,
    PolicyViolation,
    ResourceNotFound,
    ModelNotFound,
    RequestConflict,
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
    pub received: Option<Cow<'static, str>>,
}

impl ReplyError {
    pub(crate) fn received(mut self, value: &Value) -> Self {
        self.received = Some(Cow::Borrowed(match value {
            Value::Null => "null or missing",
            Value::Bool(_) => "boolean",
            Value::Number(_) => "number",
            Value::String(_) => "string",
            Value::Array(_) => "array",
            Value::Object(_) => "object",
        }));
        self
    }

    pub(crate) fn received_bytes(mut self, bytes: usize) -> Self {
        self.received = Some(Cow::Owned(format!("{bytes} bytes")));
        self
    }

    pub(crate) fn received_count(
        mut self,
        count: usize,
        singular: &'static str,
        plural: &'static str,
    ) -> Self {
        let unit = if count == 1 { singular } else { plural };
        self.received = Some(Cow::Owned(format!("{count} {unit}")));
        self
    }
}

impl ProviderError {
    pub(crate) fn at(self, field: &'static str, expected: &'static str) -> ReplyError {
        ReplyError {
            error: self,
            field,
            expected,
            received: None,
        }
    }

    // An error in a successful response can follow billable generation. Use
    // the code for classification only, never as an HTTP status or retry hint.
    pub(crate) fn embedded(value: &Value) -> Self {
        let status = value["code"]
            .as_u64()
            .and_then(|code| u16::try_from(code).ok())
            .filter(|code| (400..=599).contains(code));
        match Self::classify(status, value) {
            Self::RequestRejected => Self::CompletionError,
            error => error,
        }
    }

    // Read each standard field independently. A malformed optional field must
    // not hide a known code. Messages and extensions never select a category.
    // https://developers.openai.com/api/docs/guides/error-codes
    fn classify(status: Option<u16>, detail: &Value) -> Self {
        use ProviderError::*;
        let code = detail["code"].as_str();
        let kind = detail["type"].as_str();
        match (status, code) {
            (Some(301 | 302 | 303 | 307 | 308), _) => Redirect,
            (Some(400) | None, Some("context_length_exceeded")) => ContextLengthExceeded,
            (Some(400) | None, Some("unsupported_parameter")) => UnsupportedParameter,
            (Some(400) | None, Some("unsupported_value")) => UnsupportedValue,
            (Some(400) | None, Some("invalid_value")) => InvalidValue,
            (Some(400) | None, Some("missing_required_parameter")) => MissingRequiredParameter,
            (Some(400 | 403) | None, Some("content_policy_violation")) => PolicyViolation,
            (Some(400) | None, _)
                if kind == Some("invalid_request_error") && detail["param"] == "service_tier" =>
            {
                InvalidServiceTier
            }
            (Some(400), _) => BadRequest,
            (Some(401) | None, Some("invalid_api_key")) => InvalidApiKey,
            (Some(401), _) => AuthenticationRejected,
            (Some(402), _) => InsufficientQuota,
            (Some(403) | None, Some("misalignment_policy_violation")) => PolicyViolation,
            (Some(403), _) => AccessDenied,
            (Some(404) | None, Some("model_not_found")) => ModelNotFound,
            (Some(404), _) => ResourceNotFound,
            (Some(408), _) => RequestTimeout,
            (Some(409), _) => RequestConflict,
            (Some(422), _) => UnprocessableRequest,
            (Some(503) | None, Some("server_is_overloaded")) => ServerIsOverloaded,
            (Some(429) | None, _) => match code {
                Some("credit_balance_exhausted") => CreditBalanceExhausted,
                Some("organization_spend_limit_exceeded") => OrganizationSpendLimitExceeded,
                Some("project_spend_limit_exceeded") => ProjectSpendLimitExceeded,
                Some("api_key_spend_limit_exceeded") => ApiKeySpendLimitExceeded,
                Some("organization_usage_limit_exceeded") => OrganizationUsageLimitExceeded,
                Some("insufficient_quota") => InsufficientQuota,
                _ if kind == Some("insufficient_quota") => InsufficientQuota,
                Some("slow_down") => SlowDown,
                Some("rate_limit_exceeded") => RateLimitExceeded,
                None if detail["code"].is_null()
                    && matches!(kind, Some("rate_limit_error" | "rate_limit_exceeded")) =>
                {
                    RateLimitExceeded
                }
                _ if status.is_none() => CompletionError,
                _ => LimitReached,
            },
            (Some(500..=599), _) => ServerError,
            _ => RequestRejected,
        }
    }
}

/// A sanitized upstream failure, never an operator or agent authentication error.
#[derive(Clone, Debug, Serialize, ToSchema)]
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
    // The agent, runner and shared reports only receive the public summary.
    #[serde(skip)]
    pub(crate) diagnostic: Option<Box<ProviderDiagnostic>>,
}

// Reject duplicate standard fields before a JSON map can collapse conflicting
// codes into an apparently retryable error. Ignore unrecognized extensions.
pub(super) fn http_error(body: &[u8]) -> Option<Value> {
    #[derive(Deserialize)]
    struct Envelope {
        error: JsonObject<Detail>,
    }

    #[derive(Default, Deserialize, Serialize)]
    #[serde(default)]
    struct Detail {
        code: Value,
        r#type: Value,
        param: Value,
        message: Value,
    }

    let JsonObject(envelope) = serde_json::from_slice::<JsonObject<Envelope>>(body).ok()?;
    serde_json::to_value(envelope.error.0).ok()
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
    #[cfg(test)]
    pub(super) fn http(status: StatusCode, headers: &HeaderMap, body: &[u8]) -> Self {
        Self::from_error(status, headers, http_error(body).as_ref())
    }

    pub(super) fn from_error(
        status: StatusCode,
        headers: &HeaderMap,
        detail: Option<&Value>,
    ) -> Self {
        let detail = detail.unwrap_or(&Value::Null);
        let error = ProviderError::classify(Some(status.as_u16()), detail);
        // A bare 429 can be a billing failure. A gateway failure or timeout may
        // hide a completed, billable request. Neither is permission to replay.
        // Keep the category but withhold retry advice on malformed details.
        let kind = &detail["type"];
        let temporary = match error {
            ProviderError::ServerIsOverloaded => {
                kind.is_null() || kind == "service_unavailable_error"
            }
            ProviderError::RateLimitExceeded | ProviderError::SlowDown => {
                kind.is_null()
                    || matches!(
                        kind.as_str(),
                        Some("rate_limit_error" | "rate_limit_exceeded")
                    )
            }
            _ => false,
        } && (detail["param"].is_null() || detail["param"].is_string())
            && !headers
                .get_all("x-should-retry")
                .iter()
                .any(|v| v.as_bytes().eq_ignore_ascii_case(b"false"));
        Self {
            error,
            provider_status: Some(status.as_u16()),
            retry_after_seconds: temporary.then(|| retry_seconds(headers).unwrap_or(2)),
            diagnostic: None,
        }
    }

    pub(super) fn transport(error: &reqwest::Error, elapsed: Duration) -> Self {
        if error.is_timeout() {
            Self {
                diagnostic: Some(ProviderDiagnostic::timeout(error, elapsed)),
                ..Self::new(ProviderError::RequestTimeout)
            }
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
            diagnostic: None,
        }
    }

    pub(super) fn validation(issue: ReplyError) -> Self {
        Self {
            diagnostic: Some(ProviderDiagnostic::validation(&issue)),
            ..Self::new(issue.error)
        }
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
