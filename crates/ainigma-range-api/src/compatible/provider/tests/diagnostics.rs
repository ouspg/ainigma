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
    let response = crate::error::operator_reply::<()>(Err(Error::Provider(failure.clone())))
        .ok()
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
    let bytes = axum::body::to_bytes(response.into_body(), 4096)
        .await
        .unwrap();
    assert!(
        serde_json::from_slice::<Value>(&bytes).unwrap()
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
