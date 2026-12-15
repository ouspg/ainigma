//! Log the provider's error envelope, never a request, response body or header map.
use secrecy::ExposeSecret;
use serde_json::Value;

use super::{Access, Error};

#[derive(Clone, Copy)]
pub(super) struct Diagnostics<'a> {
    pub access: &'a Access,
    pub prompt: &'a str,
}

impl Diagnostics<'_> {
    // Even error fields sometimes include pasted request fragments. Drop that
    // field only. Keep the other fields (e.g. error code and parameter) useful.
    pub(super) fn clean<'a>(&self, field: &'a str) -> &'a str {
        let redacted = "[redacted]";
        if field.len() > 512 || field.chars().any(char::is_control) {
            return redacted;
        }
        let lower = field.to_lowercase();
        let contains = |secret: &str| {
            secret.len() <= field.len() && lower.contains(&secret.to_ascii_lowercase())
        };
        if contains(self.access.token().expose_secret())
            || self.access.account_id().is_some_and(contains)
        {
            return redacted;
        }
        if [
            "authorization",
            "bearer ",
            "basic ",
            "cookie",
            "api-key",
            "api_key",
            "access_token",
            "refresh_token",
            "id_token",
            "account_id",
            "account-id",
            "login_owner_id",
            "refresh token",
            "api key ",
            "session=",
            "token=",
            "token:",
            "secret=",
            "private key",
            "password",
            "client_secret",
            "sk-",
            "eyj",
            "://",
            "input:",
            "output:",
            "prompt:",
            "response:",
            "content:",
            "input=",
            "output=",
            "prompt=",
            "{",
        ]
        .iter()
        .any(|marker| lower.contains(marker))
        {
            return redacted;
        }
        if !self.prompt.is_empty() && echoes_prompt(&lower, self.prompt) {
            return redacted;
        }
        field
    }

    pub fn provider_error(&self, value: &Value) -> Error {
        let error = value
            .pointer("/response/error")
            .or_else(|| value.get("error"))
            .filter(|v| v.is_object())
            .unwrap_or(value);
        let field = |key: &str| error.get(key).and_then(Value::as_str);
        let code = field("code");
        let message = field("message")
            .or_else(|| field("detail"))
            .or_else(|| value.get("detail").and_then(Value::as_str))
            .or_else(|| value.pointer("/detail/0/msg").and_then(Value::as_str))
            .or_else(|| {
                value
                    .pointer("/response/incomplete_details/reason")
                    .and_then(Value::as_str)
            })
            .or_else(|| value.get("error").and_then(Value::as_str));
        // A failed response may still contain partial output. Do not copy
        // text from that output into the log via an echoed error message.
        let has_output = [
            "/response/output",
            "/output",
            "/output_text",
            "/choices",
            "/delta",
        ]
        .iter()
        .filter_map(|path| value.pointer(path))
        .any(|v| !v.is_null() && !v.as_array().is_some_and(Vec::is_empty));
        let identifier = |key| {
            field(key).map(|id| {
                if id.len() <= 96
                    && id
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || b"_.-[]".contains(&c))
                {
                    self.clean(id)
                } else {
                    "[redacted]"
                }
            })
        };
        tracing::warn!(
            code = identifier("code"),
            error_type = identifier("type"),
            param = identifier("param"),
            detail = message.map(|s| if has_output {
                "[redacted]"
            } else {
                self.clean(s)
            }),
            "provider error"
        );
        match code {
            Some("subscription_sharing_usage_limit_exceeded" | "rate_limit_exceeded") => {
                Error::Throttled
            }
            Some("subscription_sharing_usage_unavailable") => Error::Unavailable,
            Some("subscription_sharing_invalid_user") => Error::Unauthorized,
            _ => Error::InferenceFailed,
        }
    }
}

// Compare diagnostic text with each submitted turn separately. The chat
// adapter appends one JSON transcript after its static instructions.
fn echoes_prompt(field: &str, prompt: &str) -> bool {
    let echoes = |text: &str| {
        let text = text.to_lowercase();
        text.lines()
            .map(str::trim)
            .any(|line| !line.is_empty() && field.contains(line))
            || field
                .split(|c: char| !c.is_alphanumeric() && !matches!(c, '_' | '-'))
                .any(|word| word.len() >= 4 && text.contains(word))
    };
    if let Some((_, tail)) = prompt.rsplit_once('\n')
        && let Ok(chat) = serde_json::from_str::<Value>(tail)
        && let Some(message) = chat["message"].as_str()
        && let Some(history) = chat["history"].as_array()
    {
        return echoes(message)
            || history.iter().any(|pair| {
                ["user", "assistant"]
                    .iter()
                    .any(|key| pair[key].as_str().is_some_and(echoes))
            });
    }
    echoes(prompt)
}

// serde's Display text can contain the offending input, including a complete reply.
pub(super) fn parse_error(err: serde_json::Error) -> Error {
    tracing::warn!(category = ?err.classify(), line = err.line(), column = err.column(), "provider JSON parse failed");
    Error::InferenceFailed
}
