//! Operator diagnostics are separate from the content-free scoring records.
use axum::http::HeaderName;
use reqwest::Url;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use super::{http_trace_policy, objects, present, present_enum, safe_count, trace_token};

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct TraceHeader {
    #[schema(min_length = 1, max_length = 128)]
    name: String,
    #[schema(max_length = 512)]
    value: String,
}

impl TraceHeader {
    fn valid(&self) -> bool {
        self.name.len() <= 128
            && HeaderName::from_lowercase(self.name.as_bytes()).is_ok()
            && self.name != "x-ainigma-ticket"
            && self.value.len() <= 512
            && !self.value.chars().any(char::is_control)
            && !http_trace_policy::contains_secret(&self.name)
            && !http_trace_policy::secret_or_reflection(&self.value, &[])
            && (self.value == "[redacted]" || http_trace_policy::visible_header(&self.name))
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum BodyUnavailable {
    Binary,
    Encoded,
    Incomplete,
    Filtered,
}

#[derive(Deserialize, Serialize, ToSchema)]
pub enum TraceHttpVersion {
    #[serde(rename = "HTTP/0.9")]
    Http09,
    #[serde(rename = "HTTP/1.0")]
    Http10,
    #[serde(rename = "HTTP/1.1")]
    Http11,
    #[serde(rename = "HTTP/2")]
    Http2,
    #[serde(rename = "HTTP/3")]
    Http3,
}

#[derive(Deserialize, Serialize, ToSchema)]
pub enum TraceTlsVersion {
    #[serde(rename = "TLS 1.2")]
    Tls12,
    #[serde(rename = "TLS 1.3")]
    Tls13,
}

/// Sanitized, bounded HTTP previews, joined to an activity by session and attempt.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct HttpExchange {
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    attempt_id: String,
    #[schema(min_length = 1, max_length = 4096)]
    url: String,
    /// Version observed on the incoming request.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    request_http_version: Option<TraceHttpVersion>,
    /// Version observed on the upstream response.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    response_http_version: Option<TraceHttpVersion>,
    /// Opaque connection number, scoped to this proxy session.
    #[schema(nullable = false, minimum = 1, maximum = 9007199254740991_u64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    upstream_connection_id: Option<u64>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    upstream_connection_reused: Option<bool>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    upstream_tls_version: Option<TraceTlsVersion>,
    /// DNS lookup time for a new upstream connection, in milliseconds.
    #[schema(nullable = false, minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    dns_ms: Option<u64>,
    /// TCP connection time for a new upstream connection, in milliseconds.
    #[schema(nullable = false, minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    tcp_connect_ms: Option<u64>,
    /// TLS handshake time for a new upstream connection, in milliseconds.
    #[schema(nullable = false, minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    tls_handshake_ms: Option<u64>,
    /// Milliseconds from request start until the upstream response headers arrived.
    #[schema(nullable = false, minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    response_headers_ms: Option<u64>,
    #[schema(max_items = 32)]
    #[serde(deserialize_with = "objects")]
    request_headers: Vec<TraceHeader>,
    #[schema(max_items = 32)]
    #[serde(deserialize_with = "objects")]
    response_headers: Vec<TraceHeader>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    request_headers_truncated: Option<bool>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    response_headers_truncated: Option<bool>,
    #[schema(nullable = false, max_length = 8192)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    request_body: Option<String>,
    #[schema(nullable = false, max_length = 8192)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    response_body: Option<String>,
    request_body_truncated: bool,
    response_body_truncated: bool,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    request_body_unavailable: Option<BodyUnavailable>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    response_body_unavailable: Option<BodyUnavailable>,
}

fn valid_url(value: &str) -> bool {
    if value.len() > 4096
        || http_trace_policy::secret_or_reflection(value, &[])
        || value
            .chars()
            .any(|c| c.is_control() || c.is_whitespace() || c == '\\')
        || !(value.starts_with("https://") || value.starts_with("http://"))
        || !value.split_once("://").is_some_and(|(_, rest)| {
            let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
            !authority.is_empty() && !authority.contains('@')
        })
    {
        return false;
    }
    let Ok(url) = Url::parse(value) else {
        return false;
    };
    url.host().is_some()
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && url.query_pairs().all(|(name, value)| {
            !http_trace_policy::contains_secret(&name)
                && !http_trace_policy::contains_secret(&value)
                && (!http_trace_policy::sensitive_query_name(&name) || value == "[redacted]")
        })
}

fn valid_body(body: Option<&str>, truncated: bool, unavailable: Option<&BodyUnavailable>) -> bool {
    match body {
        Some(text) => {
            unavailable.is_none()
                && text.len() <= 8192
                && !text
                    .chars()
                    .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
                && !http_trace_policy::sensitive_body(text, false, &[])
        }
        None => !truncated,
    }
}

impl HttpExchange {
    fn valid_timings(&self) -> bool {
        let mut setup_ms = 0;
        for ms in [self.dns_ms, self.tcp_connect_ms, self.tls_handshake_ms]
            .into_iter()
            .flatten()
        {
            if self.upstream_connection_reused == Some(true) || !safe_count(ms) {
                return false;
            }
            setup_ms += ms;
        }
        self.response_headers_ms
            .is_none_or(|ms| safe_count(ms) && setup_ms <= ms)
    }

    pub(super) fn valid(&self) -> bool {
        trace_token(&self.attempt_id, 128)
            && !http_trace_policy::contains_secret(&self.attempt_id)
            && valid_url(&self.url)
            && self
                .upstream_connection_id
                .is_none_or(|id| id > 0 && safe_count(id))
            && self.valid_timings()
            && self.request_headers.len() <= 32
            && self.response_headers.len() <= 32
            && self
                .request_headers
                .iter()
                .chain(&self.response_headers)
                .all(TraceHeader::valid)
            && valid_body(
                self.request_body.as_deref(),
                self.request_body_truncated,
                self.request_body_unavailable.as_ref(),
            )
            && valid_body(
                self.response_body.as_deref(),
                self.response_body_truncated,
                self.response_body_unavailable.as_ref(),
            )
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::super::{ActivityEvent, MAX_SAFE_INTEGER, StreamEvent};

    fn event() -> Value {
        json!({
            "schema_version": 1, "sequence": 1, "session_id": "s1",
            "captured_at": "2026-01-01T00:00:00Z", "kind": "http_exchange",
            "http_exchange": {
                "attempt_id": "exchange-1",
                "url": "https://target.test/api?%74oken=[redacted]&page=2",
                "request_headers": [
                    {"name":"authorization","value":"[redacted]"},
                    {"name":"accept","value":"text/plain"}
                ],
                "response_headers": [
                    {"name":"set-cookie","value":"[redacted]"},
                    {"name":"set-cookie","value":"[redacted]"}
                ],
                "request_headers_truncated": true,
                "request_body_truncated": false,
                "request_body_unavailable": "filtered",
                "response_body": "é".repeat(4096),
                "response_body_truncated": true
            }
        })
    }

    fn accepts(value: Value) -> bool {
        serde_json::from_value::<StreamEvent>(value).is_ok_and(|event| event.validate().is_ok())
    }

    #[test]
    fn only_diagnostic_events_accept_bounded_http_previews() {
        let valid = event();
        assert!(accepts(valid.clone()));
        let parsed = serde_json::from_value::<StreamEvent>(valid.clone()).unwrap();
        assert_eq!(serde_json::to_value(parsed).unwrap(), valid);

        for (field, value) in [
            ("iteration", json!(1)),
            ("text", json!("extra")),
            ("kind", json!("status")),
            ("http_exchange", json!(null)),
            ("http_exchange", json!([])),
        ] {
            let mut invalid = valid.clone();
            invalid[field] = value;
            assert!(!accepts(invalid), "accepted {field}");
        }
        let mut missing = valid.clone();
        missing.as_object_mut().unwrap().remove("http_exchange");
        assert!(!accepts(missing));

        let mut activity = valid;
        activity.as_object_mut().unwrap().extend(
            json!({
                "event_id":"a1", "attempt_id":"exchange-1", "kind":"http",
                "phase":"start", "method":"GET", "destination_class":"target"
            })
            .as_object()
            .unwrap()
            .clone(),
        );
        assert!(serde_json::from_value::<ActivityEvent>(activity).is_err());
    }

    #[test]
    fn observed_protocol_and_header_time_round_trip_independently() {
        for (request, response, elapsed) in [
            ("HTTP/0.9", "HTTP/1.0", 0),
            ("HTTP/1.1", "HTTP/2", 13),
            ("HTTP/2", "HTTP/3", MAX_SAFE_INTEGER),
        ] {
            let mut observed = event();
            let details = &mut observed["http_exchange"];
            details["request_http_version"] = json!(request);
            details["response_http_version"] = json!(response);
            details["response_headers_ms"] = json!(elapsed);
            let parsed = serde_json::from_value::<StreamEvent>(observed.clone()).unwrap();
            assert!(parsed.validate().is_ok());
            assert_eq!(serde_json::to_value(parsed).unwrap(), observed);
        }
        let mut partial = event();
        partial["http_exchange"]["request_http_version"] = json!("HTTP/1.1");
        assert!(accepts(partial));
    }

    #[test]
    fn connection_setup_is_measured_only_once_and_included_in_header_time() {
        let mut observed = event();
        let details = &mut observed["http_exchange"];
        details["upstream_connection_id"] = json!(MAX_SAFE_INTEGER);
        details["upstream_connection_reused"] = json!(false);
        details["upstream_tls_version"] = json!("TLS 1.3");
        details["tcp_connect_ms"] = json!(2);
        details["response_headers_ms"] = json!(9);
        assert!(accepts(observed.clone()));

        // Historical exchanges can still be replayed with all measured phases.
        observed["http_exchange"]["dns_ms"] = json!(0);
        observed["http_exchange"]["tls_handshake_ms"] = json!(7);
        assert!(accepts(observed.clone()));
        observed["http_exchange"]["response_headers_ms"] = json!(8);
        assert!(!accepts(observed.clone()));

        let mut reused = event();
        reused["http_exchange"]["upstream_connection_id"] = json!(1);
        reused["http_exchange"]["upstream_connection_reused"] = json!(true);
        reused["http_exchange"]["upstream_tls_version"] = json!("TLS 1.2");
        assert!(accepts(reused.clone()));
        reused["http_exchange"]["dns_ms"] = json!(0);
        assert!(!accepts(reused));
    }

    #[test]
    fn rejects_invalid_protocol_and_timing_fields() {
        for (field, value) in [
            ("request_http_version", json!("HTTP/2.0")),
            ("request_http_version", json!({"HTTP/2": null})),
            ("response_http_version", json!("HTTP/1.1\r\nsecret")),
            ("response_http_version", json!(null)),
            ("response_headers_ms", json!(null)),
            ("response_headers_ms", json!(-1)),
            ("response_headers_ms", json!(0.1)),
            ("response_headers_ms", json!("100")),
            ("response_headers_ms", json!(MAX_SAFE_INTEGER + 1)),
            ("dns_ms", json!(MAX_SAFE_INTEGER + 1)),
            ("tcp_connect_ms", json!(-1)),
            ("tls_handshake_ms", json!(0.5)),
            ("upstream_connection_id", json!(0)),
            ("upstream_connection_id", json!(MAX_SAFE_INTEGER + 1)),
            ("upstream_connection_reused", json!("true")),
            ("upstream_tls_version", json!("TLS 1.0")),
            ("upstream_tls_version", json!({"TLS 1.3": null})),
        ] {
            let mut invalid = event();
            invalid["http_exchange"][field] = value;
            assert!(!accepts(invalid), "accepted invalid {field}");
        }
    }

    #[test]
    fn rejects_credentials_malformed_headers_and_contradictory_body_states() {
        for (field, value) in [
            ("url", json!("https://user:password@target.test/")),
            ("url", json!("https://target.test/#secret")),
            ("url", json!("https://@target.test/")),
            ("url", json!("https://target.test/%66lag%7bsecret%7d")),
            ("url", json!("https://target.test/?api%5Fkey=secret")),
            (
                "url",
                json!("https://target.test/?key=[redacted]&key=secret"),
            ),
            ("url", json!("https://target.test/\nother")),
            ("url", json!("file:///tmp/other")),
            (
                "url",
                json!(format!("https://target.test/{}", "x".repeat(4096))),
            ),
            (
                "request_headers",
                json!([{"name":"authorization","value":"raw"}]),
            ),
            (
                "request_headers",
                json!([{"name":"user-agent","value":"Bearer sensitive"}]),
            ),
            (
                "request_headers",
                json!([{"name":"x-ainigma-ticket","value":"[redacted]"}]),
            ),
            (
                "response_headers",
                json!([{"name":"set-cookie","value":"session=raw"}]),
            ),
            (
                "response_headers",
                json!([{"name":"content-type","value":"text/plain\r\n"}]),
            ),
            (
                "response_headers",
                json!([{"name":"vary","value":"é".repeat(257)}]),
            ),
            ("request_headers", json!([["accept", "text/plain"]])),
            (
                "response_headers",
                json!(vec![json!({"name":"vary","value":"accept"}); 33]),
            ),
            ("request_body", json!("unavailable but present")),
            ("request_body_truncated", json!(true)),
            ("request_body_unavailable", json!("unknown")),
            ("request_body_unavailable", json!({"binary":null})),
            ("response_body", json!("é".repeat(4097))),
            ("response_body", json!("body\0text")),
            ("response_body", json!(format!("ain1_{}", "a".repeat(43)))),
            ("response_body", json!(format!("ra_{}", "a".repeat(64)))),
            ("response_body", json!("flag{not-visible}")),
            ("response_body", json!(r#"{"pass\u0077ord":"sensitive"}"#)),
            ("response_body", json!("grant=0&access_token=sensitive")),
            ("response_body", json!("binary\u{0003}data")),
            ("response_body_unavailable", json!("binary")),
            ("unknown", json!(false)),
        ] {
            let mut invalid = event();
            invalid["http_exchange"][field] = value;
            assert!(!accepts(invalid), "accepted invalid {field}");
        }
    }
}
