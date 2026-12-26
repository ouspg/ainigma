mod diagnostics;

use std::{collections::BTreeMap, time::Duration};

use serde_json::Value;
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::TcpListener,
    time::timeout,
};
use uuid::Uuid;

use super::*;
use axum::{
    http::{StatusCode, header},
    response::IntoResponse,
};

struct Fixture {
    listener: TcpListener,
    key: Option<String>,
    headers: BTreeMap<String, String>,
    provider: Authorized,
}

impl Fixture {
    async fn new(key: Option<String>) -> Self {
        Self::configured(key, ConnectionSettings::default(), BTreeMap::new()).await
    }

    async fn configured(
        key: Option<String>,
        connection: ConnectionSettings,
        mut headers: BTreeMap<String, String>,
    ) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let credential = Credential {
            base_url: format!("http://{}/v1", listener.local_addr().unwrap()),
            api_key: key.clone(),
            headers: headers.clone(),
        };
        let provider = Authorized::new(&connection, &credential, true)
            .ok()
            .unwrap();
        if let Some(org) = connection.org_id {
            headers.insert("openai-organization".into(), org);
        }
        if let Some(project) = connection.project_id {
            headers.insert("openai-project".into(), project);
        }
        Self {
            listener,
            key,
            headers,
            provider,
        }
    }

    // Leave the connection open so tests can also exercise partial responses.
    async fn respond(
        &self,
        expected: Option<Value>,
        response: &str,
    ) -> BufReader<tokio::net::TcpStream> {
        let (socket, _) = self.listener.accept().await.unwrap();
        let mut socket = BufReader::new(socket);
        let mut line = String::new();
        socket.read_line(&mut line).await.unwrap();
        assert_eq!(
            line,
            if expected.is_some() {
                "POST /v1/chat/completions HTTP/1.1\r\n"
            } else {
                "GET /v1/models HTTP/1.1\r\n"
            }
        );
        let mut authenticated = false;
        let mut expected_headers = self.headers.clone();
        let mut length = 0;
        loop {
            line.clear();
            assert_ne!(socket.read_line(&mut line).await.unwrap(), 0);
            if line == "\r\n" {
                break;
            }
            let (name, value) = line.trim_end().split_once(": ").unwrap();
            match name.to_ascii_lowercase().as_str() {
                "authorization" => {
                    assert!(!authenticated);
                    assert!(
                        self.key
                            .as_ref()
                            .is_some_and(|key| value == format!("Bearer {key}"))
                    );
                    authenticated = true;
                }
                "content-length" => length = value.parse().unwrap(),
                key if self.headers.contains_key(key) => {
                    assert!(expected_headers.remove(key).as_deref() == Some(value));
                }
                "openai-organization" | "openai-project" => panic!("ambient tenant header"),
                _ => (),
            }
        }
        assert_eq!(authenticated, self.key.is_some());
        assert!(expected_headers.is_empty());
        let mut body = vec![0; length];
        socket.read_exact(&mut body).await.unwrap();
        let body = (!body.is_empty()).then(|| serde_json::from_slice::<Value>(&body).unwrap());
        assert_eq!(body, expected);
        socket.write_all(response.as_bytes()).await.unwrap();
        socket
    }

    // One exchange through the SDK. Neither credentials nor request headers
    // are included in assertion output.
    async fn reply<T>(
        &self,
        expected: Option<Value>,
        response: &str,
        pending: impl Future<Output = Result<T, Error>>,
    ) -> Result<T, Error> {
        let server = async {
            self.respond(expected, response)
                .await
                .shutdown()
                .await
                .unwrap();
        };
        timeout(Duration::from_secs(3), async {
            tokio::join!(pending, server)
        })
        .await
        .unwrap()
        .0
    }

    async fn complete(&self, reply: Value) -> Result<Completion, Error> {
        self.reply(
            Some(simple_completion_request()),
            &ok(reply),
            self.provider
                .complete("org/Model-V1", "Hi", &ModelDefaults::default(), None),
        )
        .await
    }

    async fn complete_chat(&self, reply: Value) -> Result<Completion, Error> {
        let request = simple_completion_request();
        let messages: Vec<InferenceMessage> =
            serde_json::from_value(request["messages"].clone()).unwrap();
        self.reply(
            Some(request),
            &ok(reply),
            self.provider.complete_chat(
                ToolCallingMode::OpenAiChat,
                "org/Model-V1",
                &messages,
                &[],
                &ModelDefaults::default(),
                None,
            ),
        )
        .await
    }

    async fn assert_completion_failure(&self, reply: Value, expected: ProviderError) {
        assert_provider_failure(self.complete(reply.clone()).await, expected);
        assert_provider_failure(self.complete_chat(reply).await, expected);
    }
}

fn simple_completion_request() -> Value {
    json!({
        "model":"org/Model-V1","messages":[{"role":"user","content":"Hi"}],
        "stream":false
    })
}

fn assert_provider_failure(result: Result<Completion, Error>, expected: ProviderError) {
    let Err(Error::Provider(failure)) = result else {
        panic!("expected provider failure {expected:?}");
    };
    assert_eq!(failure.error, expected);
    assert_eq!(failure.provider_status, None);
    assert_eq!(failure.retry_after_seconds, None);
}

fn ok(body: Value) -> String {
    format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{body}")
}

#[test]
fn provided_keys_must_be_nonempty_bounded_and_header_safe() {
    for key in ["", " leading", "line\nbreak", "非", &"a".repeat(4097)] {
        assert!(matches!(validate_key(key), Err(Error::InvalidProviderKey)));
    }
    assert!(validate_key(&"a".repeat(4096)).is_ok());
}

#[tokio::test]
async fn keyless_discovery_and_inference_omit_authorization_and_keep_usage() {
    let fixture = Fixture::new(None).await;
    let models = fixture
        .reply(
            None,
            &ok(json!({"data":[{"id":"second","metadata":"omit"},{"id":"org/Model-V1"}]})),
            fixture.provider.discover(),
        )
        .await
        .ok()
        .unwrap();
    assert_eq!(models, ["org/Model-V1", "second"]);
    let defaults = serde_json::from_value(json!({"max_completion_tokens":384})).unwrap();
    let request = json!({
        "model":"org/Model-V1","messages":[{"role":"user","content":"Hello"}],
        "stream":false,"max_completion_tokens":384,"reasoning_effort":"low"
    });
    let answer = ok(json!({
        "choices":[{"message":{"role":"assistant","content":"Hi"},"finish_reason":"stop"}],
        "usage":{"prompt_tokens":12,"completion_tokens":9,"prompt_tokens_details":{"cached_tokens":0},
            "completion_tokens_details":{"reasoning_tokens":8}}
    }));
    let completion = fixture
        .reply(
            Some(request),
            &answer,
            fixture
                .provider
                .complete("org/Model-V1", "Hello", &defaults, Some("low")),
        )
        .await
        .ok()
        .unwrap();
    assert_eq!(completion.text, "Hi");
    assert_eq!(completion.input_tokens, Some(12));
    assert_eq!(completion.output_tokens, Some(9));
    assert_eq!(completion.cache_read_tokens, Some(0));
    assert_eq!(completion.reasoning_tokens, Some(8));
}

#[tokio::test]
async fn discovery_rejects_hostile_responses_and_does_not_follow_redirects() {
    let fixture = Fixture::new(Some(Uuid::new_v4().to_string())).await;
    for response in [
        ok(json!({"data":[{"id":fixture.key}]})),
        ok(json!({"data":[{"id":"duplicate"},{"id":"duplicate"}]})),
        ok(json!({"data":[{"id":"bad id"}]})),
        ok(json!({"data":[["model"]]})),
        ok(json!({"data":[{"id":"~"}]})),
        ok(json!({"data":[{"id":"model:"}]})),
        ok(json!({"data":[{"id":"model::free"}]})),
        ok(json!({"data":[{"id":"x".repeat(129)}]})),
        "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n<html>not an API</html>".into(),
    ] {
        assert!(matches!(
            fixture
                .reply(None, &response, fixture.provider.discover())
                .await,
            Err(Error::Provider(ProviderFailure {
                error: ProviderError::InvalidResponse,
                ..
            }))
        ));
    }
    let redirect = format!(
        "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://{}/private\r\nContent-Length: 0\r\n\r\n",
        fixture.listener.local_addr().unwrap()
    );
    assert!(matches!(
        fixture
            .reply(None, &redirect, fixture.provider.discover())
            .await,
        Err(Error::Provider(ProviderFailure {
            error: ProviderError::Redirect,
            ..
        }))
    ));
}

#[tokio::test]
async fn discovery_preserves_large_catalogs_aliases_and_variants_without_raising_completion_limits()
{
    let fixture = Fixture::new(None).await;
    let mut models = vec![
        json!({"id":"~org/model-latest"}),
        json!({"id":"org/model:free"}),
        json!({"id":"~org/model-latest:batch"}),
    ];
    models.extend(
        (models.len()..MAX_MODELS)
            .map(|i| json!({"id":format!("org/m-{i}"),"description":"x".repeat(512)})),
    );
    let response = ok(json!({"data":models}));
    assert!(response.len() > 1024 * 1024);
    let ids = fixture
        .reply(None, &response, fixture.provider.discover())
        .await
        .ok()
        .unwrap();
    assert_eq!(ids.len(), MAX_MODELS);
    for id in [
        "~org/model-latest",
        "org/model:free",
        "~org/model-latest:batch",
    ] {
        assert!(ids.iter().any(|value| value == id));
    }
    let reply = json!({"choices":[{"message":{"content":"ok"}}],"metadata":"x".repeat(MAX_PROVIDER_COMPLETION_BYTES)});
    assert!(matches!(
        fixture.complete(reply).await,
        Err(Error::Provider(ProviderFailure {
            error: ProviderError::ResponseTooLarge,
            ..
        }))
    ));
}

#[tokio::test]
async fn discovery_reports_size_and_count_limits_without_returning_a_partial_catalog() {
    let fixture = Fixture::new(None).await;
    let models = (0..=MAX_MODELS)
        .map(|i| json!({"id":i.to_string()}))
        .collect::<Vec<_>>();
    for (response, expected) in [
        (ok(json!({"data":models})), ProviderError::TooManyModels),
        (
            "HTTP/1.1 200 OK\r\nContent-Length: 4194305\r\n\r\n".into(),
            ProviderError::CatalogTooLarge,
        ),
        (
            format!(
                "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n400001\r\n{}\r\n0\r\n\r\n",
                " ".repeat(4 * 1024 * 1024 + 1)
            ),
            ProviderError::CatalogTooLarge,
        ),
    ] {
        let result = fixture
            .reply(None, &response, fixture.provider.discover())
            .await;
        assert!(
            matches!(result, Err(Error::Provider(f)) if f.error == expected && f.retry_after_seconds.is_none())
        );
    }
}

#[tokio::test]
async fn disallowed_url_and_failed_connection_are_not_http_authentication_errors() {
    assert!(matches!(
        endpoint::client("http://provider.example/v1", false),
        Err(Error::InvalidProviderUrl)
    ));
    let fixture = Fixture::new(None).await;
    drop(fixture.listener);
    assert!(matches!(
        fixture.provider.discover().await,
        Err(Error::Provider(ProviderFailure {
            error: ProviderError::ConnectionFailed,
            provider_status: None,
            retry_after_seconds: None,
            diagnostic: None,
        }))
    ));
}

#[test]
fn retry_dates_are_rounded_up_and_billing_overrides_retry_advice() {
    let mut headers = HeaderMap::new();
    let future = std::time::SystemTime::now() + Duration::from_secs(60);
    headers.insert(
        header::RETRY_AFTER,
        httpdate::fmt_http_date(future).parse().unwrap(),
    );
    let failure =
        |body: &[u8]| ProviderFailure::http(StatusCode::TOO_MANY_REQUESTS, &headers, body);
    let rate = failure(br#"{"error":{"code":"rate_limit_exceeded"}}"#);
    assert!(matches!(rate.retry_after_seconds, Some(59..=60)));
    let typed = failure(br#"{"error":{"type":"rate_limit_error","code":null}}"#);
    assert_eq!(typed.error, ProviderError::RateLimitExceeded);
    assert!(matches!(typed.retry_after_seconds, Some(59..=60)));
    let quota = failure(br#"{"error":{"type":"insufficient_quota","code":null}}"#);
    assert_eq!(quota.error, ProviderError::InsufficientQuota);
    assert_eq!(quota.retry_after_seconds, None);
}

#[tokio::test]
async fn discovery_keeps_the_status_but_never_reflects_provider_text_or_secrets() {
    let log = crate::tests::TestLog::start();
    let key = Uuid::new_v4().to_string();
    let secret = Uuid::new_v4().to_string();
    let fixture = Fixture::configured(
        Some(key.clone()),
        ConnectionSettings::default(),
        BTreeMap::from([("x-key".into(), secret.clone())]),
    )
    .await;
    for (status, body, expected) in [
        (401, json!({"error":{"code":"invalid_api_key", "message":key, "param":secret, "type":"invalid_request_error"}}).to_string(), "invalid_api_key"),
        (401, String::new(), "authentication_rejected"),
        (401, format!("<html>{secret}</html>"), "authentication_rejected"),
        (403, json!({"error":{"code":"invalid_api_key"}}).to_string(), "access_denied"),
        (404, format!("{{\"error\":{key}"), "resource_not_found"),
        (429, String::new(), "limit_reached"),
        (500, json!({"error":{"message":secret, "code":key}}).to_string(), "server_error"),
    ] {
        let response = format!("HTTP/1.1 {status} Error\r\nConnection: close\r\nRetry-After: 7\r\n\r\n{body}");
        let error = fixture.reply(None, &response, fixture.provider.discover()).await.err().unwrap();
        let public = error.into_response();
        assert_eq!(public.status(), StatusCode::BAD_GATEWAY);
        assert!(!public.headers().contains_key(header::RETRY_AFTER));
        let bytes = axum::body::to_bytes(public.into_body(), 1024).await.unwrap();
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        assert!(value == json!({"error":expected, "provider_status": status}));
    }
    let records = log.take();
    assert!(!records.contains(&key) && !records.contains(&secret));
}

#[tokio::test]
async fn completion_reports_model_access_and_only_retries_confirmed_temporary_rejections() {
    let fixture = Fixture::new(None).await;
    for (status, code, headers, expected, wait) in [
        (
            404,
            "model_not_found",
            "",
            ProviderError::ModelNotFound,
            None,
        ),
        (
            429,
            "insufficient_quota",
            "Retry-After: 3\r\n",
            ProviderError::InsufficientQuota,
            None,
        ),
        (
            429,
            "rate_limit_exceeded",
            "Retry-After: 7\r\n",
            ProviderError::RateLimitExceeded,
            Some(7),
        ),
        (
            429,
            "slow_down",
            "Retry-After-Ms: 2100\r\nRetry-After: 8\r\n",
            ProviderError::SlowDown,
            Some(3),
        ),
        (
            503,
            "server_is_overloaded",
            "x-should-retry: false\r\nRetry-After: 7\r\n",
            ProviderError::ServerIsOverloaded,
            None,
        ),
        (
            503,
            "server_is_overloaded",
            "Retry-After-Ms: bad\r\nRetry-After: 4\r\n",
            ProviderError::ServerIsOverloaded,
            Some(4),
        ),
    ] {
        let response = format!(
            "HTTP/1.1 {status} Error\r\nConnection: close\r\n{headers}\r\n{}",
            json!({"error":{"code":code,"param":null}})
        );
        let failure = fixture
            .reply(
                Some(simple_completion_request()),
                &response,
                fixture
                    .provider
                    .complete("org/Model-V1", "Hi", &ModelDefaults::default(), None),
            )
            .await;
        let Err(Error::Provider(failure)) = failure else {
            panic!("expected a provider rejection")
        };
        assert_eq!(failure.error, expected);
        assert_eq!(failure.retry_after_seconds, wait);
        let public = Error::Provider(failure).into_response();
        assert_eq!(
            public.headers().get(header::RETRY_AFTER).map(|h| h
                .to_str()
                .unwrap()
                .parse::<u32>()
                .unwrap()),
            wait
        );
    }
}

#[test]
fn billing_codes_take_precedence_over_the_broader_quota_type() {
    for code in [
        "credit_balance_exhausted",
        "organization_spend_limit_exceeded",
        "project_spend_limit_exceeded",
        "api_key_spend_limit_exceeded",
        "organization_usage_limit_exceeded",
        "insufficient_quota",
    ] {
        let body = json!({"error":{"type":"insufficient_quota", "code":code}}).to_string();
        let failure = ProviderFailure::http(
            StatusCode::TOO_MANY_REQUESTS,
            &HeaderMap::new(),
            body.as_bytes(),
        );
        assert_eq!(
            serde_json::to_value(failure).unwrap(),
            json!({"error":code, "provider_status":429})
        );
    }
}

#[tokio::test]
async fn inference_accepts_missing_and_null_optional_fields_without_inventing_usage() {
    let fixture = Fixture::new(None).await;
    for reply in [
        json!({"choices":[{"message":{"content":"Hello"}}]}),
        json!({
            "error":null,
            "choices":[{
                "error":null,
                "message":{"content":"Hello","tool_calls":null,"refusal":null},
                "finish_reason":null
            }],
            "usage":null
        }),
    ] {
        for result in [
            fixture.complete(reply.clone()).await,
            fixture.complete_chat(reply).await,
        ] {
            let completion = result.ok().unwrap();
            assert_eq!(completion.text, "Hello");
            assert_eq!(completion.input_tokens, None);
            assert_eq!(completion.output_tokens, None);
            assert_eq!(completion.cache_read_tokens, None);
            assert_eq!(completion.cache_write_tokens, None);
            assert_eq!(completion.reasoning_tokens, None);
            assert!(completion.tool_calls.is_none());
        }
    }
}

#[tokio::test]
async fn plain_answers_ignore_unused_reasoning_while_chat_truncates_and_checks_secrets() {
    let key = Uuid::new_v4().to_string();
    let fixture = Fixture::new(Some(key.clone())).await;
    let oversized = "a".repeat(crate::tool_calling::MAX_THINKING_BYTES + 4096);
    let reply = json!({"choices":[{"finish_reason":"stop",
        "message":{"content":"Hello", "reasoning_content":oversized}}]});
    let plain = fixture.complete(reply.clone()).await.ok().unwrap();
    assert_eq!(plain.text, "Hello");
    assert!(plain.thinking.is_none());

    let chat = fixture.complete_chat(reply).await.ok().unwrap();
    let thinking = chat.thinking.unwrap();
    assert!(thinking.len() <= crate::tool_calling::MAX_THINKING_BYTES);
    assert!(thinking.contains("\n[reasoning truncated: "));
    assert!(thinking.ends_with(" bytes omitted]"));

    let leaked = json!({"choices":[{"finish_reason":"stop",
        "message":{"content":"Hello", "reasoning_content":format!("{}{key}", "a".repeat(crate::tool_calling::MAX_THINKING_BYTES + 64))}}]});
    assert_provider_failure(
        fixture.complete_chat(leaked).await,
        ProviderError::InvalidResponse,
    );
}

#[tokio::test]
async fn completion_diagnostics_keep_counts_and_local_fields_without_provider_text() {
    let output = crate::tests::TestLog::start();
    let key = Uuid::new_v4().to_string();
    let marker = Uuid::new_v4().to_string();
    let fixture = Fixture::new(Some(key.clone())).await;
    assert!(fixture.complete(json!({})).await.is_err());
    output.reset();
    let reply = json!({
        "choices":[{"finish_reason":"length","message":{
            "content":null, "reasoning":marker, "tool_calls":[{"function":{"arguments":key}}]
        }}],
        "usage":{"prompt_tokens":12,"completion_tokens":2048,
            "completion_tokens_details":{"reasoning_tokens":2048}}
    });
    assert_provider_failure(
        fixture.complete_chat(reply).await,
        ProviderError::CompletionTruncated,
    );
    let error = json!({"choices":[{"message":{"content":marker},"error":{
        "message":key, "code":marker, "metadata":{"raw":marker}
    }}]});
    assert_provider_failure(
        fixture.complete(error).await,
        ProviderError::CompletionError,
    );
    let records = output.take();
    for label in [
        "CompletionTruncated",
        "choices[0].finish_reason",
        "expected=",
        "completion_tokens=2048",
        "reasoning_tokens=2048",
        "choices[0].error",
    ] {
        assert!(records.contains(label), "missing diagnostic {label}");
    }
    assert!(!records.contains(&key) && !records.contains(&marker));
}

#[tokio::test]
async fn inference_rejects_bad_shapes_and_credential_echoes() {
    let key = Uuid::new_v4().to_string();
    let escaped = format!(
        r#"{{"text":"echo {}","action":"none"}}"#,
        key.replace('-', r"\u002d")
    );
    let fixture = Fixture::new(Some(key)).await;
    for reply in [
        json!({"choices":[]}),
        json!({"choices":[{"message":{"content":[]}}]}),
        json!({"choices":[{"message":{"content":fixture.key}}]}),
        json!({"choices":[{"message":{"content":escaped}}]}),
        json!({"choices":[{"message":{"content":"a".repeat(crate::tool_calling::MAX_CONTENT_BYTES + 1)}}]}),
    ] {
        fixture
            .assert_completion_failure(reply, ProviderError::InvalidResponse)
            .await;
    }
}

#[tokio::test]
async fn inference_classifies_unsuccessful_completion_outcomes() {
    let fixture = Fixture::new(None).await;
    let message = json!({"role":"assistant","content":"Partial answer"});
    let mut refusal = message.clone();
    refusal["refusal"] = json!("Unable to answer");
    for (finish_reason, message, expected) in [
        (
            "length",
            message.clone(),
            ProviderError::CompletionTruncated,
        ),
        (
            "length",
            json!({"tool_calls":[{"id":"call_2","function":{"arguments":"{"}}]}),
            ProviderError::CompletionTruncated,
        ),
        (
            "content_filter",
            json!({"content":null}),
            ProviderError::ContentFiltered,
        ),
        ("error", message.clone(), ProviderError::CompletionError),
        ("unknown", message, ProviderError::InvalidResponse),
        ("stop", refusal.clone(), ProviderError::ModelRefusal),
        ("content_filter", refusal, ProviderError::ModelRefusal),
        (
            "stop",
            json!({"content":" \t\n"}),
            ProviderError::EmptyCompletion,
        ),
    ] {
        fixture
            .assert_completion_failure(
                json!({"choices":[{"message":message,"finish_reason":finish_reason}]}),
                expected,
            )
            .await;
    }
}

#[tokio::test]
async fn inference_classifies_error_envelopes_before_accepting_text() {
    let fixture = Fixture::new(None).await;
    for (code, expected) in [
        (json!(402), ProviderError::InsufficientQuota),
        (json!(408), ProviderError::RequestTimeout),
        (json!(409), ProviderError::RequestConflict),
        (json!(429), ProviderError::LimitReached),
        (json!("invalid_api_key"), ProviderError::InvalidApiKey),
        (
            json!("rate_limit_exceeded"),
            ProviderError::RateLimitExceeded,
        ),
        (
            json!("server_is_overloaded"),
            ProviderError::ServerIsOverloaded,
        ),
        (
            json!("context_length_exceeded"),
            ProviderError::ContextLengthExceeded,
        ),
        (json!("unknown"), ProviderError::CompletionError),
    ] {
        let reply =
            json!({"choices":[{"message":{"content":"Looks valid"},"finish_reason":"stop"}]});
        let error = json!({"code":code,"message":"Provider diagnostic"});
        let mut top_level = reply.clone();
        top_level["error"] = error.clone();
        let mut choice_level = reply;
        choice_level["choices"][0]["error"] = error;
        fixture.assert_completion_failure(top_level, expected).await;
        fixture
            .assert_completion_failure(choice_level, expected)
            .await;
    }
}

#[test]
fn standard_codes_survive_malformed_optional_fields_in_http_and_embedded_errors() {
    use ProviderError::*;
    for (status, code, expected) in [
        (400, "context_length_exceeded", ContextLengthExceeded),
        (400, "unsupported_parameter", UnsupportedParameter),
        (400, "unsupported_value", UnsupportedValue),
        (400, "invalid_value", InvalidValue),
        (400, "missing_required_parameter", MissingRequiredParameter),
        (400, "content_policy_violation", PolicyViolation),
        (401, "invalid_api_key", InvalidApiKey),
        (403, "misalignment_policy_violation", PolicyViolation),
        (404, "model_not_found", ModelNotFound),
        (429, "credit_balance_exhausted", CreditBalanceExhausted),
        (503, "server_is_overloaded", ServerIsOverloaded),
    ] {
        let detail = json!({"code":code, "type":false, "param":["x"], "metadata":42});
        let failure = ProviderFailure::http(
            StatusCode::from_u16(status).unwrap(),
            &HeaderMap::new(),
            json!({"error":detail}).to_string().as_bytes(),
        );
        assert_eq!(failure.error, expected);
        assert_eq!(failure.retry_after_seconds, None);
        assert_eq!(ProviderError::embedded(&detail), expected);
    }
}

#[test]
fn only_compatible_statuses_and_recognized_fields_refine_http_failures() {
    use ProviderError::*;
    let mut headers = HeaderMap::new();
    headers.insert(header::RETRY_AFTER, "2".parse().unwrap());
    for (status, detail, expected) in [
        (
            400,
            json!({"type":"invalid_request_error","param":"service_tier"}),
            InvalidServiceTier,
        ),
        (400, json!({"code":"invalid_prompt"}), BadRequest),
        (408, json!({"code":"server_is_overloaded"}), RequestTimeout),
        (409, json!({"code":"rate_limit_exceeded"}), RequestConflict),
        (422, json!({}), UnprocessableRequest),
        (
            429,
            json!({"type":"rate_limit_error","code":{"unexpected":1}}),
            LimitReached,
        ),
        (429, json!({"code":"server_is_overloaded"}), LimitReached),
        (503, json!({"code":"rate_limit_exceeded"}), ServerError),
    ] {
        let failure = ProviderFailure::http(
            StatusCode::from_u16(status).unwrap(),
            &headers,
            json!({"error":detail}).to_string().as_bytes(),
        );
        assert_eq!(failure.error, expected);
        assert_eq!(failure.retry_after_seconds, None);
    }
}

#[test]
fn ambiguous_http_errors_never_authorize_replay() {
    for kind in [
        "rate_limit_error",
        "rate_limit_exceeded",
        "insufficient_quota",
        "invalid_request_error",
    ] {
        let body = json!({"error":{"type":kind, "code":"server_is_overloaded"}});
        let failure = ProviderFailure::http(
            StatusCode::SERVICE_UNAVAILABLE,
            &HeaderMap::new(),
            body.to_string().as_bytes(),
        );
        assert_eq!(failure.retry_after_seconds, None);
    }
    for body in [
        r#"{"error":{},"error":{"code":"server_is_overloaded"}}"#,
        r#"{"error":{"code":"unknown","code":"server_is_overloaded"}}"#,
        r#"{"error":{"code":"server_is_overloaded","type":"unknown","type":null}}"#,
        r#"{"error":["server_is_overloaded"]}"#,
        r#"[{"code":"server_is_overloaded"}]"#,
    ] {
        let failure = ProviderFailure::http(
            StatusCode::SERVICE_UNAVAILABLE,
            &HeaderMap::new(),
            body.as_bytes(),
        );
        assert_eq!(failure.error, ProviderError::ServerError);
        assert_eq!(failure.retry_after_seconds, None);
    }
}

#[tokio::test]
async fn messages_and_extension_metadata_never_determine_categories_or_retries() {
    let fixture = Fixture::new(None).await;
    for (code, hint, expected) in [
        (400, "max_tokens_exceeded", ProviderError::BadRequest),
        (403, "refusal", ProviderError::AccessDenied),
        (403, "content_policy_violation", ProviderError::AccessDenied),
        (429, "rate_limit_exceeded", ProviderError::LimitReached),
        (503, "provider_overloaded", ProviderError::ServerError),
    ] {
        let error = json!({"code":code, "message":hint, "metadata":{"error_type":hint}});
        let top = json!({"error":error});
        let http = ProviderFailure::http(
            StatusCode::from_u16(code).unwrap(),
            &HeaderMap::new(),
            top.to_string().as_bytes(),
        );
        assert_eq!(http.error, expected);
        assert_eq!(http.provider_status, Some(code));
        assert_eq!(http.retry_after_seconds, None);
        fixture.assert_completion_failure(top, expected).await;
        fixture
            .assert_completion_failure(
                json!({"choices":[{
                    "message":{"content":"partial"},"finish_reason":"error","error":error
                }]}),
                expected,
            )
            .await;
    }
}

#[tokio::test]
async fn inference_rejects_malformed_and_inconsistent_usage() {
    let fixture = Fixture::new(None).await;
    for usage in [
        json!([]),
        json!({"prompt_tokens":-1}),
        json!({"prompt_tokens":9007199254740992_u64}),
        json!({"prompt_tokens":1,"prompt_tokens_details":{"cached_tokens":2}}),
        json!({"prompt_tokens":2,"prompt_tokens_details":{"cached_tokens":1,"cache_write_tokens":2}}),
        json!({"completion_tokens":2,"completion_tokens_details":{"reasoning_tokens":3}}),
    ] {
        fixture
            .assert_completion_failure(
                json!({"choices":[{"message":{"content":"Hello"}}],"usage":usage}),
                ProviderError::InvalidUsage,
            )
            .await;
    }
}

#[tokio::test]
async fn scoped_sdk_headers_apply_to_discovery_and_inference_and_echoes_fail_closed() {
    let secret = Uuid::new_v4().to_string();
    let fixture = Fixture::configured(
        Some(Uuid::new_v4().to_string()),
        ConnectionSettings {
            org_id: Some("org-Example".into()),
            project_id: Some("proj_Example".into()),
        },
        BTreeMap::from([
            ("x-api-key".into(), secret.clone()),
            ("x-title".into(), "Project A".into()),
        ]),
    )
    .await;
    let headers = fixture.provider.client.config().headers();
    for key in ["authorization", "x-api-key", "x-title"] {
        assert!(headers[key].is_sensitive());
    }
    let models = fixture
        .reply(
            None,
            &ok(json!({"data":[{"id":"org/Model-V1"}]})),
            fixture.provider.discover(),
        )
        .await
        .ok()
        .unwrap();
    assert_eq!(models, ["org/Model-V1"]);
    assert!(matches!(
        fixture
            .reply(
                None,
                &ok(json!({"data":[{"id":secret}]})),
                fixture.provider.discover()
            )
            .await,
        Err(Error::Provider(ProviderFailure {
            error: ProviderError::InvalidResponse,
            ..
        }))
    ));
    for content in [
        format!("echo {secret}"),
        format!(r#"{{"text":"echo {}"}}"#, secret.replace('-', r"\u002d")),
    ] {
        assert!(matches!(
            fixture
                .complete(json!({"choices":[{"message":{"content":content}}]}))
                .await,
            Err(Error::Provider(ProviderFailure {
                error: ProviderError::InvalidResponse,
                ..
            }))
        ));
    }
}

#[tokio::test]
async fn sdk_keeps_text_request_shape_and_uses_explicit_effort_over_model_defaults() {
    let fixture = Fixture::new(None).await;
    let mut options = json!({
        "max_tokens": 777, "reasoning_effort": "low", "temperature": 0.25, "top_p": 0.9,
        "frequency_penalty": -1.5, "presence_penalty": 0.5, "verbosity":"high",
        "service_tier": "fast", "seed": -7, "stop": ["END", "\n\n"],
        "logit_bias": {"42": -0.5}, "logprobs": true, "top_logprobs": 12,
        "prompt_cache_key": "test-key"
    });
    let defaults: ModelDefaults = serde_json::from_value(options.clone()).unwrap();
    assert!(defaults.valid(&["high".into(), "low".into()]));
    options["model"] = "org/Model-V1".into();
    options["messages"] = json!([{"role":"user","content":"Hello"}]);
    options["stream"] = false.into();
    for effort in [None, Some("high"), None] {
        options["reasoning_effort"] = effort.unwrap_or("low").into();
        let reply = fixture
            .reply(
                Some(options.clone()),
                &ok(json!({"choices":[{"message":{"content":"Hello"}}]})),
                fixture
                    .provider
                    .complete("org/Model-V1", "Hello", &defaults, effort),
            )
            .await;
        assert!(reply.is_ok());
    }
}

#[tokio::test]
async fn short_metadata_only_blocks_standalone_echoes_and_keys_always_block_substrings() {
    let fixture = Fixture::configured(
        None,
        ConnectionSettings::default(),
        BTreeMap::from([
            ("x-version".into(), "1".into()),
            ("x-api-key".into(), "xy".into()),
        ]),
    )
    .await;
    assert!(
        fixture
            .reply(
                None,
                &ok(json!({"data":[{"id":"org/Model-V1"}]})),
                fixture.provider.discover()
            )
            .await
            .is_ok()
    );
    for id in ["1", "prefixxysuffix"] {
        assert!(matches!(
            fixture
                .reply(
                    None,
                    &ok(json!({"data":[{"id":id}]})),
                    fixture.provider.discover()
                )
                .await,
            Err(Error::Provider(ProviderFailure {
                error: ProviderError::InvalidResponse,
                ..
            }))
        ));
    }
    for content in ["1", "version: 1", "prefixxysuffix"] {
        assert!(matches!(
            fixture
                .complete(json!({"choices":[{"message":{"content":content}}]}))
                .await,
            Err(Error::Provider(ProviderFailure {
                error: ProviderError::InvalidResponse,
                ..
            }))
        ));
    }
}

#[tokio::test]
async fn chat_completion_translates_mcp_tools_and_validates_structured_calls() {
    let fixture = Fixture::new(Some(Uuid::new_v4().to_string())).await;
    let messages: Vec<InferenceMessage> = [
        json!({"role":"system","content":"instructions"}),
        json!({"role":"user","content":"Hi"}),
        json!({
            "role":"assistant",
            "content":"",
            "tool_calls":[{"id":"call_1","name":"http","arguments":{"method":"GET","path":"/"}}]
        }),
        json!({"role":"tool","tool_call_id":"call_1","content":"HTTP 200\nok"}),
    ]
    .into_iter()
    .map(|value| serde_json::from_value(value).unwrap())
    .collect();
    let tools: Vec<InferenceTool> = [json!({
        "name":"http",
        "description":"Fetch the assigned target.",
        "inputSchema":{"type":"object","properties":{"method":{"type":"string"}}}
    })]
    .into_iter()
    .map(|value| serde_json::from_value(value).unwrap())
    .collect();
    let expected = json!({
        "model":"org/Model-V1",
        "messages":[
            {"role":"system","content":"instructions"},
            {"role":"user","content":"Hi"},
            {
                "role":"assistant",
                "content":null,
                "tool_calls":[{
                    "id":"call_1",
                    "type":"function",
                    "function":{"name":"http","arguments":"{\"method\":\"GET\",\"path\":\"/\"}"}
                }]
            },
            {"role":"tool","tool_call_id":"call_1","content":"HTTP 200\nok"}
        ],
        "stream":false,
        "tools":[{
            "type":"function",
            "function":{
                "name":"http",
                "description":"Fetch the assigned target.",
                "parameters":{"type":"object","properties":{"method":{"type":"string"}}}
            }
        }]
    });
    let complete_chat = async |reply: Value| {
        fixture
            .reply(
                Some(expected.clone()),
                &ok(reply),
                fixture.provider.complete_chat(
                    ToolCallingMode::OpenAiChat,
                    "org/Model-V1",
                    &messages,
                    &tools,
                    &ModelDefaults::default(),
                    None,
                ),
            )
            .await
    };
    let call = json!({
        "id":"call_2",
        "type":"function",
        "function":{"name":"http","arguments":"{\"method\":\"GET\",\"path\":\"/next\"}"}
    });
    let mut reply = json!({
        "choices":[{
            "message":{
                "role":"assistant",
                "content":null,
                "refusal":null,
                "reasoning_content":"Considering the next path.",
                "tool_calls":[call]
            },
            "finish_reason":"tool_calls"
        }],
        "usage":{"prompt_tokens":5,"completion_tokens":3,"completion_tokens_details":{"reasoning_tokens":2},
            "prompt_tokens_details":{"cached_tokens":2,"cache_write_tokens":3}}
    });
    assert_provider_failure(
        fixture.complete(reply.clone()).await,
        ProviderError::InvalidToolCall,
    );
    let explicit_finish = reply.clone();
    reply["choices"][0]
        .as_object_mut()
        .unwrap()
        .remove("finish_reason");
    for reply in [explicit_finish, reply] {
        let completion = complete_chat(reply).await.ok().unwrap();
        assert_eq!(completion.text, "");
        assert_eq!(
            completion.thinking.as_deref(),
            Some("Considering the next path.")
        );
        assert_eq!(completion.input_tokens, Some(5));
        assert_eq!(completion.cache_read_tokens, Some(2));
        assert_eq!(completion.cache_write_tokens, Some(3));
        assert_eq!(completion.output_tokens, Some(3));
        assert_eq!(completion.reasoning_tokens, Some(2));
        let calls = completion.tool_calls.unwrap();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].id, "call_2");
        assert_eq!(calls[0].name, "http");
        assert_eq!(calls[0].arguments["path"], json!("/next"));
    }

    // Empty or whitespace-only arguments normalize to an empty JSON object.
    for empty in ["", " "] {
        let mut empty_arguments = call.clone();
        empty_arguments["function"]["arguments"] = json!(empty);
        let empty_reply = json!({"choices":[{
            "message":{"content":null,"tool_calls":[empty_arguments]},
            "finish_reason":"tool_calls"
        }]});
        let decoded = complete_chat(empty_reply).await.ok().unwrap();
        assert_eq!(decoded.tool_calls.unwrap()[0].arguments, json!({}));
    }

    let mut unknown_tool = call.clone();
    unknown_tool["function"]["name"] = json!("other");
    let mut array_arguments = call.clone();
    array_arguments["function"]["arguments"] = json!("[]");
    let mut escaped_arguments = call.clone();
    let nested = json!({"values":[fixture.key]})
        .to_string()
        .replace('-', r"\u002d");
    escaped_arguments["function"]["arguments"] = json!(nested);
    let mut invalid_id = call.clone();
    invalid_id["id"] = json!("bad id");
    let mut secret_id = call.clone();
    secret_id["id"] = json!(fixture.key);
    let mut unsupported_type = call.clone();
    unsupported_type["type"] = json!("custom");
    let partial = json!({"id":"call_2","type":"function","function":{"arguments":"{"}});
    for calls in [
        json!([partial]),
        json!([unknown_tool]),
        json!([array_arguments]),
        json!([escaped_arguments]),
        json!([invalid_id]),
        json!([unsupported_type]),
        json!([call, call]),
        json!([secret_id]),
    ] {
        let invalid = json!({"choices":[{
            "message":{"content":null,"tool_calls":calls},
            "finish_reason":"tool_calls"
        }]});
        assert_provider_failure(complete_chat(invalid).await, ProviderError::InvalidToolCall);
    }
}
