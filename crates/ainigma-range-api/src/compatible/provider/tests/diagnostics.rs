use super::*;
use crate::tests::TestLog;

fn provider_failure<T>(result: Result<T, Error>) -> ProviderFailure {
    match result {
        Err(Error::Provider(failure)) => failure,
        _ => panic!("expected a provider failure"),
    }
}

fn diagnostic(failure: &ProviderFailure) -> Value {
    serde_json::to_value(failure.diagnostic.as_ref()).unwrap()
}

async fn assert_public_failure(failure: ProviderFailure, expected: Value) {
    let response = Error::Provider(failure).into_response();
    assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
    assert!(!response.headers().contains_key(header::RETRY_AFTER));
    let body = axum::body::to_bytes(response.into_body(), 4096)
        .await
        .unwrap();
    assert!(serde_json::from_slice::<Value>(&body).ok() == Some(expected));
}

async fn operator_failure_body(failure: ProviderFailure) -> Value {
    let response = crate::error::operator_reply::<()>(Err(Error::Provider(failure)))
        .ok()
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
    assert!(!response.headers().contains_key(header::RETRY_AFTER));
    let body = axum::body::to_bytes(response.into_body(), 4096)
        .await
        .unwrap();
    serde_json::from_slice(&body).unwrap()
}

async fn discover_failure(fixture: &Fixture, body: &str, content_type: &str) -> ProviderFailure {
    let response = format!(
        "HTTP/1.1 418 Rejected\r\nContent-Type: {content_type}\r\nConnection: close\r\n\r\n{body}"
    );
    provider_failure(
        fixture
            .reply(None, &response, fixture.provider.discover())
            .await,
    )
}

async fn assert_stalled_discovery(
    status: Option<u16>,
    expected_status: Option<u16>,
    expected_phase: Option<&str>,
) {
    let log = TestLog::start();
    let key = Uuid::new_v4().to_string();
    let header_secret = Uuid::new_v4().to_string();
    let body_marker = "private partial body marker";
    let mut fixture = Fixture::configured(
        Some(key.clone()),
        ConnectionSettings::default(),
        BTreeMap::from([("x-test-key".into(), header_secret.clone())]),
    )
    .await;
    let http = reqwest::Client::builder()
        .timeout(Duration::from_millis(500))
        .no_proxy()
        .retry(reqwest::retry::never())
        .build()
        .unwrap();
    fixture.provider.client =
        fixture
            .provider
            .client
            .with_http_service(tower::service_fn(move |request| {
                transport(http.clone(), request)
            }));

    let response = status.map_or_else(String::new, |status| {
        let body = format!(r#"{{"error":{{"message":"{key} {header_secret} {body_marker}""#);
        format!(
            "HTTP/1.1 {status} Stalled\r\nContent-Type: application/json\r\nContent-Length: {}\r\nRetry-After: 7\r\n\r\n{body}",
            body.len() + 2
        )
    });
    let (result, _connection) = timeout(Duration::from_secs(3), async {
        tokio::join!(
            fixture.provider.discover(),
            fixture.respond(None, &response)
        )
    })
    .await
    .unwrap();
    let failure = provider_failure(result);
    let records = log.take();
    let expected_public = json!({"error":"request_timeout","provider_status":expected_status});
    let operator = operator_failure_body(failure.clone()).await;
    let mut expected_operator = expected_public.clone();
    if let Some(phase) = expected_phase {
        let message = operator["diagnostic"]["message"].as_str().unwrap();
        assert!(message.contains(phase));
        expected_operator["diagnostic"] = json!({"message":message});
        assert!(!records.contains(message));
    }
    let operator_body = operator.to_string();
    for private in [key.as_str(), header_secret.as_str(), body_marker] {
        assert!(!operator_body.contains(private));
        assert!(!records.contains(private));
    }
    assert!(operator == expected_operator);
    assert_public_failure(failure, expected_public).await;
}

#[tokio::test]
async fn client_timeout_before_response_headers_is_operator_only() {
    assert_stalled_discovery(None, None, Some("response headers")).await;
}

#[tokio::test]
async fn client_timeout_reading_successful_response_body_is_operator_only() {
    assert_stalled_discovery(Some(200), None, Some("response body")).await;
}

#[tokio::test]
async fn stalled_error_body_preserves_upstream_http_timeout_status() {
    assert_stalled_discovery(Some(408), Some(408), None).await;
}

#[tokio::test]
async fn upstream_http_failure_keeps_generic_details_out_of_public_responses_and_logs() {
    let log = TestLog::start();
    let fixture = Fixture::new(None).await;
    discover_failure(&fixture, "{}", "application/json").await;
    log.reset();

    let details = json!({
        "message": "The upstream queue refused this request",
        "code": "queue_refused",
        "type": "queue_error",
        "param": "priority"
    });
    let mut reply = json!({"error":details});
    reply["error"]["metadata"] = json!({"raw":"internal metadata marker"});
    reply["error"]["other"] = json!("unsupported provider field marker");
    let failure = discover_failure(&fixture, &reply.to_string(), "application/json").await;
    assert!(diagnostic(&failure) == details);
    assert!(
        operator_failure_body(failure.clone()).await
            == json!({
                "error":"request_rejected", "provider_status":418, "diagnostic":details
            })
    );
    assert_public_failure(
        failure,
        json!({"error":"request_rejected","provider_status":418}),
    )
    .await;

    let records = log.take();
    assert!(records.contains("provider request failed"));
    for private in [
        "The upstream queue refused this request",
        "queue_refused",
        "queue_error",
        "priority",
        "internal metadata marker",
        "unsupported provider field marker",
    ] {
        assert!(!records.contains(private));
    }
}

#[tokio::test]
async fn discovery_checks_embedded_errors_before_returning_a_catalog() {
    let fixture = Fixture::new(None).await;
    let detail = json!({"code":"invalid_api_key", "message":"Key was rejected"});
    for reply in [
        json!({"error":detail}),
        json!({"error":detail, "data":[{"id":"model"}]}),
    ] {
        let failure = provider_failure(
            fixture
                .reply(None, &ok(reply), fixture.provider.discover())
                .await,
        );
        assert!(diagnostic(&failure) == detail);
        assert_public_failure(
            failure,
            json!({"error":"invalid_api_key","provider_status":null}),
        )
        .await;
    }
}

#[tokio::test]
async fn invalid_json_reports_a_local_label_without_reflecting_the_response() {
    let fixture = Fixture::new(None).await;
    let response = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n<html>private</html>";
    let failure = provider_failure(
        fixture
            .reply(None, response, fixture.provider.discover())
            .await,
    );
    assert!(
        diagnostic(&failure)
            == json!({
                "field":"response","expected":"JSON object matching the endpoint","received":"malformed JSON"
            })
    );
    assert_public_failure(
        failure,
        json!({"error":"invalid_response","provider_status":null}),
    )
    .await;
}

#[tokio::test]
async fn embedded_numeric_error_keeps_diagnostics_without_an_http_status_or_retry() {
    let log = TestLog::start();
    let fixture = Fixture::new(None).await;
    assert!(fixture.complete(json!({})).await.is_err());
    log.reset();
    let message = "Provider limited this completion after generation started";
    let detail = json!({"message":message,"code":429,"type":"custom_error","param":"input"});
    for reply in [
        json!({"error":detail}),
        json!({"choices":[{"error":detail,"message":{"content":"partial output"}}]}),
    ] {
        let failure = provider_failure(fixture.complete_chat(reply).await);
        let value = diagnostic(&failure);
        assert!(value["message"] == message);
        assert!(value["code"] == "429");
        assert!(value["type"] == "custom_error");
        assert!(value["param"] == "input");
        assert_public_failure(
            failure,
            json!({"error":"limit_reached","provider_status":null}),
        )
        .await;
    }
    let records = log.take();
    assert!(records.contains("provider completion rejected"));
    assert!(!records.contains(message));
    assert!(!records.contains("custom_error"));
    assert!(!records.contains("partial output"));
}

#[tokio::test]
async fn local_reply_validation_supplies_the_field_and_expected_shape() {
    let fixture = Fixture::new(None).await;
    let failure = provider_failure(fixture.complete(json!({"choices":[]})).await);
    let value = diagnostic(&failure);
    assert!(value["field"] == "choices");
    assert!(value["expected"] == "exactly one choice");
    assert!(value["received"] == "array");
    assert_public_failure(
        failure,
        json!({"error":"invalid_response","provider_status":null}),
    )
    .await;
}

#[tokio::test]
async fn upstream_diagnostics_omit_credential_echoes_and_non_json_bodies() {
    let log = TestLog::start();
    let key = Uuid::new_v4().to_string();
    let header_secret = Uuid::new_v4().to_string();
    let fixture = Fixture::configured(
        Some(key.clone()),
        ConnectionSettings::default(),
        BTreeMap::from([("x-test-key".into(), header_secret.clone())]),
    )
    .await;
    let escaped_key = key.replace('-', r"\u002d");
    let escaped_header = header_secret.replace('-', r"\u002d");
    let detail = json!({
        "message": format!("Upstream echoed {key}"),
        "code": "upstream_rejected",
        "type": format!(r#"{{"key":"{escaped_key}"}}"#),
        "param": format!(r#"{{"value":"{escaped_header}"}}"#),
        "metadata": {"raw":header_secret}
    });
    let reply = json!({"error":detail});
    let upstream = discover_failure(&fixture, &reply.to_string(), "application/json").await;
    let embedded = provider_failure(fixture.complete(reply).await);
    for failure in [&upstream, &embedded] {
        let value = diagnostic(failure);
        assert!(value["code"] == "upstream_rejected");
        for field in ["message", "type", "param", "metadata"] {
            assert!(value.get(field).is_none());
        }
    }
    assert_public_failure(
        upstream,
        json!({"error":"request_rejected","provider_status":418}),
    )
    .await;
    assert_public_failure(
        embedded,
        json!({"error":"completion_error","provider_status":null}),
    )
    .await;

    let body = format!("<html>non-JSON body {key} {header_secret}</html>");
    let failure = discover_failure(&fixture, &body, "text/html").await;
    assert!(diagnostic(&failure).is_null());
    assert_public_failure(
        failure,
        json!({"error":"request_rejected","provider_status":418}),
    )
    .await;
    let records = log.take();
    for private in [&key, &header_secret, &escaped_key, &escaped_header] {
        assert!(!records.contains(private));
    }
    assert!(!records.contains("non-JSON body"));
}

#[tokio::test]
async fn upstream_diagnostics_bound_unicode_fields_after_checking_for_secrets() {
    let key = Uuid::new_v4().to_string();
    let fixture = Fixture::new(Some(key.clone())).await;
    let reply = json!({"error":{
        "message": "é".repeat(1025),
        "code": "é".repeat(129),
        "type": "é".repeat(129),
        "param": format!("{}{key}", "x".repeat(124))
    }});
    let failure = discover_failure(&fixture, &reply.to_string(), "application/json").await;
    let value = diagnostic(&failure);
    assert!(value["message"] == "é".repeat(1024));
    assert!(value["code"] == "é".repeat(128));
    assert!(value["type"] == "é".repeat(128));
    assert!(value.get("param").is_none());
    assert_public_failure(
        failure,
        json!({"error":"request_rejected","provider_status":418}),
    )
    .await;
}

#[tokio::test]
async fn local_size_and_count_rejections_report_safe_numeric_diagnostics() {
    let log = TestLog::start();
    let fixture = Fixture::new(None).await;
    assert!(fixture.complete(json!({})).await.is_err());
    log.reset();

    let calls = (0..33)
        .map(|i| {
            json!({
                "id": format!("call_{i}"),
                "type": "function",
                "function": {"name": "http", "arguments": "{}"}
            })
        })
        .collect::<Vec<_>>();
    let too_many = provider_failure(
        fixture
            .complete_chat(json!({
                "choices": [{"finish_reason": "tool_calls", "message": {"content": null, "tool_calls": calls}}]
            }))
            .await,
    );
    assert!(
        diagnostic(&too_many)
            == json!({
                "field": "message.tool_calls",
                "expected": "array of at most 32 calls",
                "received": "33 calls"
            })
    );
    assert_public_failure(
        too_many,
        json!({"error": "too_many_tool_calls", "provider_status": null}),
    )
    .await;

    let oversized_content = provider_failure(
        fixture
            .complete_chat(json!({
                "choices": [{"finish_reason": "stop", "message": {"content": "x".repeat(32 * 1024 + 1)}}]
            }))
            .await,
    );
    assert!(
        diagnostic(&oversized_content)
            == json!({
                "field": "message.content",
                "expected": "at most 32768 bytes",
                "received": "32769 bytes"
            })
    );
    assert_public_failure(
        oversized_content,
        json!({"error": "invalid_response", "provider_status": null}),
    )
    .await;

    let records = log.take();
    assert!(records.contains("TooManyToolCalls"));
    assert!(records.contains("33 calls"));
    assert!(records.contains("32769 bytes"));
}
