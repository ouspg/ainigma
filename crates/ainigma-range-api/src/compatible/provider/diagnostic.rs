//! Display-only details. Neither classification nor retries consume this type.
use std::{borrow::Cow, fmt, sync::LazyLock, time::Duration};

use axum::http::{HeaderMap, header::AUTHORIZATION};
use regex::Regex;
use serde::Serialize;
use serde_json::Value;
use utoipa::ToSchema;

use super::{ProviderError, ProviderFailure, ReplyError, echoes_header};

/// Only the authenticated operator's catalog and chat routes opt into this envelope.
#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct OperatorProviderFailure {
    // Both wire objects reject extra properties. Flattening the agent schema
    // would generate an allOf that forbids adding the diagnostic field.
    error: ProviderError,
    #[schema(required = true, minimum = 300, maximum = 999)]
    provider_status: Option<u16>,
    #[schema(nullable = false, minimum = 1, maximum = 4294967295_u32)]
    #[serde(skip_serializing_if = "Option::is_none")]
    retry_after_seconds: Option<u32>,
    #[schema(nullable = false)]
    #[serde(skip_serializing_if = "Option::is_none")]
    diagnostic: Option<Box<ProviderDiagnostic>>,
}

impl From<ProviderFailure> for OperatorProviderFailure {
    fn from(failure: ProviderFailure) -> Self {
        Self {
            error: failure.error,
            provider_status: failure.provider_status,
            retry_after_seconds: failure.retry_after_seconds,
            diagnostic: failure.diagnostic,
        }
    }
}

/// Untrusted, bounded provider text and Range's own validation labels.
#[derive(Clone, Default, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ProviderDiagnostic {
    #[schema(nullable = false, max_length = 1024)]
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(skip_serializing_if = "Option::is_none")]
    code: Option<String>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    kind: Option<String>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(skip_serializing_if = "Option::is_none")]
    param: Option<String>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(skip_serializing_if = "Option::is_none")]
    field: Option<&'static str>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(skip_serializing_if = "Option::is_none")]
    expected: Option<&'static str>,
    #[schema(nullable = false, max_length = 128)]
    #[serde(skip_serializing_if = "Option::is_none")]
    received: Option<Cow<'static, str>>,
}

impl fmt::Debug for ProviderDiagnostic {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ProviderDiagnostic([private])")
    }
}

// Check the decoded value before truncation, including the key without its
// Authorization scheme. Never copy a header or arbitrary error metadata.
fn display_text(raw: &str, headers: &HeaderMap, limit: usize) -> Option<String> {
    static CREDENTIAL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\b(?:bearer\s+\S+|sk-[a-z0-9_*-]{6,})").expect("literal regex")
    });
    let sensitive = |text: &str| {
        CREDENTIAL.is_match(text)
            || headers.iter().any(|(name, value)| {
                let Ok(value) = value.to_str() else {
                    return false;
                };
                if name == AUTHORIZATION {
                    return text.contains(value.strip_prefix("Bearer ").unwrap_or(value));
                }
                !value.is_empty() && echoes_header(text, name.as_str(), value)
            })
    };
    // A provider can put an additional encoded document inside a string.
    // Drop escaped fields instead of trying to interpret nested payloads.
    if raw.contains('\\') || sensitive(raw) {
        return None;
    }
    let text: String = raw
        .trim()
        .chars()
        .take(limit)
        .map(|c| match c {
            '\u{061c}'
            | '\u{200e}'
            | '\u{200f}'
            | '\u{2028}'..='\u{202e}'
            | '\u{2066}'..='\u{2069}' => ' ',
            c if c.is_control() => ' ',
            c => c,
        })
        .collect();
    (!text.trim().is_empty() && !sensitive(&text)).then_some(text)
}

impl ProviderDiagnostic {
    // Only the local HTTP client can identify this phase. A provider can also
    // report a timeout in a complete HTTP 200 response.
    pub(super) fn timeout(error: &reqwest::Error, elapsed: Duration) -> Box<Self> {
        let phase = if error.is_connect() {
            "while connecting to the provider"
        } else if error.is_body() || error.is_decode() {
            // reqwest reports errors reading Response::chunk as decode errors.
            "while reading the response body"
        } else {
            "before receiving response headers"
        };
        Box::new(Self {
            message: Some(format!(
                "Range timed out after {} ms {phase}.",
                elapsed.as_millis()
            )),
            ..Self::default()
        })
    }

    pub(super) fn validation(issue: &ReplyError) -> Box<Self> {
        Box::new(Self {
            field: Some(issue.field),
            expected: Some(issue.expected),
            received: issue.received.clone(),
            ..Self::default()
        })
    }

    pub(super) fn upstream(error: &Value, headers: &HeaderMap) -> Option<Box<Self>> {
        let fields = error.as_object()?;
        let text = |name, limit| display_text(fields.get(name)?.as_str()?, headers, limit);
        let message = text("message", 1024);
        let kind = text("type", 128);
        let param = text("param", 128);
        let code = match fields.get("code") {
            Some(Value::Number(n)) => display_text(&n.to_string(), headers, 128),
            _ => text("code", 128),
        };
        if message.is_none() && kind.is_none() && code.is_none() && param.is_none() {
            return None;
        }
        Some(Box::new(Self {
            message,
            kind,
            param,
            code,
            ..Self::default()
        }))
    }

    pub(super) fn completion(issue: &ReplyError, reply: &Value, headers: &HeaderMap) -> Box<Self> {
        let embedded = match issue.field {
            "error" => Some(&reply["error"]),
            "choices[0].error" => Some(&reply["choices"][0]["error"]),
            _ => None,
        };
        if let Some(error) = embedded {
            let mut diagnostic = Self::upstream(error, headers).unwrap_or_default();
            diagnostic.field = Some(issue.field);
            return diagnostic;
        }
        Self::validation(issue)
    }
}
