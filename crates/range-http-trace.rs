//! Shared policy for HTTP diagnostics in the proxy, runner and range API.

use std::sync::LazyLock;

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Policy {
    secret_pattern: String,
    visible_headers: Vec<String>,
    sensitive_names: Vec<String>,
    sensitive_fragments: Vec<String>,
}

static POLICY: LazyLock<Policy> = LazyLock::new(|| {
    serde_json::from_str(include_str!(
        "../cyber-range/client/src/http-trace-policy.json"
    ))
    .expect("valid HTTP trace policy")
});

pub fn contains_secret(value: &str) -> bool {
    static SECRET: LazyLock<regex::Regex> = LazyLock::new(|| {
        regex::RegexBuilder::new(&POLICY.secret_pattern)
            .case_insensitive(true)
            .build()
            .expect("valid HTTP secret pattern")
    });
    SECRET.is_match(value)
}

pub fn visible_header(name: &str) -> bool {
    POLICY.visible_headers.iter().any(|header| header == name)
}

pub fn sensitive_query_name(decoded_name: &str) -> bool {
    let name: String = decoded_name
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .map(|ch| ch.to_ascii_lowercase())
        .collect();
    POLICY.sensitive_names.contains(&name)
        || POLICY
            .sensitive_fragments
            .iter()
            .any(|part| name.contains(part))
}

pub fn secret_or_reflection(value: &str, secrets: &[String]) -> bool {
    let decoded = percent_encoding::percent_decode_str(value).decode_utf8_lossy();
    contains_secret(value)
        || contains_secret(&decoded)
        || secrets
            .iter()
            .any(|secret| value.contains(secret) || decoded.contains(secret))
}

fn sensitive_text(raw: &str) -> bool {
    let text = percent_encoding::percent_decode_str(raw).decode_utf8_lossy();
    text.split(['\n', '\r', '&', ';', ',', '{', '<', ' '])
        .any(|field| {
            field
                .split_once(['=', ':'])
                .is_some_and(|(key, _)| sensitive_query_name(key))
        })
}

fn sensitive_json(value: &serde_json::Value, secrets: &[String]) -> bool {
    match value {
        serde_json::Value::Object(fields) => fields.iter().any(|(key, value)| {
            sensitive_query_name(key)
                || secret_or_reflection(key, secrets)
                || sensitive_json(value, secrets)
        }),
        serde_json::Value::Array(items) => items.iter().any(|item| sensitive_json(item, secrets)),
        serde_json::Value::String(text) => {
            secret_or_reflection(text, secrets) || sensitive_text(text)
        }
        _ => false,
    }
}

/// Reject incomplete or ambiguous structured previews. Inspect decoded strings
/// and object keys as well as the raw representation to catch JSON escaping.
pub fn sensitive_body(raw: &str, json: bool, secrets: &[String]) -> bool {
    if secret_or_reflection(raw, secrets) || sensitive_text(raw) {
        return true;
    }
    if json || raw.trim_start().starts_with(['{', '[', '"']) {
        return match serde_json::from_str(raw) {
            Ok(value) => sensitive_json(&value, secrets),
            Err(_) => true,
        };
    }
    false
}
