use axum::http::{Method, header::AUTHORIZATION};

use super::*;

fn diagnostics() -> Diagnostics<'static> {
    static GRANT: LazyLock<Access> = LazyLock::new(grant);
    Diagnostics {
        access: &GRANT,
        prompt: "fixture-private-prompt",
    }
}

fn grant() -> Access {
    Access::Plan("fixture-grant".into())
}

fn codex_grant() -> Access {
    Access::Codex {
        token: "fixture-codex-grant".into(),
        account_id: "fixture-workspace".into(),
    }
}

fn list(entries: Value) -> Result<Vec<Model>, Error> {
    catalog(json!({"models": entries}).to_string().as_bytes(), &grant())
}

fn listed() -> Value {
    json!({
        "slug":"fixture", "display_name":"Fixture Model", "visibility":"list",
        "is_default":true, "instructions":"private",
        "supported_reasoning_levels":[{"effort":"high"},{"effort":"low"}],
        "default_reasoning_level":"high",
    })
}

#[test]
fn catalog_preserves_visible_order_and_rechecks_the_explicit_effort() {
    let models = list(json!([
        listed(),
        {"visibility":"hidden", "instructions":"private"},
        {"slug":"another", "display_name":"Another", "default_reasoning_level":"high"},
    ]))
    .ok()
    .unwrap();
    assert_eq!(models.len(), 2);
    assert_eq!(models[0].id, "fixture");
    assert_eq!(models[0].name, "Fixture Model");
    assert!(models[0].is_default);
    assert_eq!(models[0].efforts, ["high", "low"]);
    assert_eq!(models[0].default_effort.as_deref(), Some("high"));
    assert_eq!(models[1].id, "another");
    assert_eq!(models[1].default_effort, None);
    assert!(validate_selection(&models, "fixture", Some("low")).is_ok());
    assert!(validate_selection(&models, "fixture", None).is_ok());
    assert_eq!(
        validate_selection(&models, "another", Some("high")),
        Err(Error::InvalidInput)
    );
    assert_eq!(
        validate_selection(&models, "missing", None),
        Err(Error::InvalidInput)
    );
}

#[test]
fn catalog_rejects_ambiguous_malformed_or_oversized_projections() {
    for (field, invalid) in [
        ("slug", json!("Bad:id")),
        ("display_name", json!("<untrusted>")),
        ("display_name", json!("fixture-grant")),
        ("visibility", Value::Null),
        ("default_reasoning_level", json!("medium")),
        (
            "supported_reasoning_levels",
            json!([{"effort":"high"},{"effort":"high"}]),
        ),
        ("supported_reasoning_levels", json!([["high"]])),
    ] {
        let mut entry = listed();
        entry[field] = invalid;
        assert_eq!(list(json!([entry])).err(), Some(Error::InferenceFailed));
    }
    let mut other = listed();
    other["slug"] = "other".into();
    assert!(list(json!([listed(), other])).is_err());
    other["slug"] = "fixture".into();
    other["is_default"] = false.into();
    assert!(list(json!([listed(), other])).is_err());
    assert!(list(Value::Array(vec![json!({"visibility":"hidden"}); 513])).is_err());
    let many = (0..257).map(|id| json!({"slug":format!("id-{id}"),"display_name":"Model"}));
    assert!(list(Value::Array(many.collect())).is_err());
    assert!(
        catalog(
            br#"{"models":[{"slug":"a","slug":"b","display_name":"C"}]}"#,
            &grant()
        )
        .is_err()
    );
}

#[test]
fn fixed_destinations_and_fresh_tool_free_input() {
    let plain = input(&grant(), "fixture", None, "Hello", None)
        .ok()
        .unwrap();
    assert_eq!(
        plain,
        json!({
            "model":"fixture","input":[{"role":"user","content":"Hello"}],
            "store":false,"stream":true,"tools":[],
        })
    );
    let schema = json!({"type":"object","properties":{"answer":{"type":"boolean"}}});
    let body = input(&grant(), "fixture", Some("low"), "Hello", Some(&schema))
        .ok()
        .unwrap();
    assert_eq!(body["reasoning"], json!({"effort":"low"}));
    assert_eq!(
        body["text"]["format"],
        json!({
            "type":"json_schema","name":"decision","strict":true,"schema":schema,
        })
    );
    for (data, verb, path, mime) in [
        (None, Method::GET, "models", JSON),
        (Some(&body), Method::POST, "responses", EVENTS),
    ] {
        let req = request(&grant(), data).ok().unwrap().build().unwrap();
        assert_eq!(
            req.url().as_str(),
            format!("https://api.openai.com/v1/{path}")
        );
        assert_eq!(req.method(), verb);
        assert_eq!(req.headers()[ACCEPT], mime);
        assert_eq!(req.headers()[CONTENT_TYPE], JSON);
        assert_eq!(req.headers()[CACHE_CONTROL], "no-store");
        assert!(req.headers()[AUTHORIZATION].is_sensitive());
        assert!(req.headers()[AUTHORIZATION] == "Bearer fixture-grant");
        for header in [
            "chatgpt-account-id",
            "originator",
            "openai-beta",
            "user-agent",
        ] {
            assert!(!req.headers().contains_key(header));
        }
        assert_eq!(req.body().is_some(), data.is_some());
    }
    assert!(input(&grant(), "bad:model", None, "message", None).is_err());
    assert!(input(&grant(), "fixture", Some("low\n"), "message", None).is_err());
    assert!(input(&grant(), "fixture", None, " \n", None).is_err());
    assert!(input(&grant(), "fixture", None, &"é".repeat(16385), None).is_err());
}

#[test]
fn verified_codex_profile_binds_both_requests_to_its_account() {
    let access = codex_grant();
    let raw = json!({"models":[listed()]}).to_string();
    let models = catalog(raw.as_bytes(), &access).ok().unwrap();
    assert!(validate_selection(&models, "fixture", Some("low")).is_ok());
    let body = input(&access, "fixture", Some("low"), "Hello", None)
        .ok()
        .unwrap();
    assert!(body["instructions"].as_str().is_some_and(|s| !s.is_empty()));
    assert_eq!(
        body["input"][0]["content"],
        json!([{"type":"input_text","text":"Hello"}])
    );
    assert_eq!(body["store"], false);
    assert_eq!(body["tools"], json!([]));
    for (data, verb, path) in [
        (None, Method::GET, "models?client_version=0.171.0"),
        (Some(&body), Method::POST, "responses"),
    ] {
        let req = request(&access, data).ok().unwrap().build().unwrap();
        assert_eq!(
            req.url().as_str(),
            format!("https://chatgpt.com/backend-api/codex/{path}")
        );
        assert_eq!(req.method(), verb);
        let headers = req.headers();
        assert!(headers[AUTHORIZATION].is_sensitive());
        assert!(headers[AUTHORIZATION] == "Bearer fixture-codex-grant");
        assert!(headers["chatgpt-account-id"].is_sensitive());
        assert!(headers["chatgpt-account-id"] == "fixture-workspace");
        assert_eq!(headers["originator"], "codex_cli_rs");
        assert_eq!(headers["openai-beta"], "responses=experimental");
        assert_eq!(headers[USER_AGENT], "codex_cli_rs/0.171.0");
    }
    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    assert!(stream.feed(sse(&completed("ok")).as_bytes()).is_ok());
    let result = stream.finish("fixture", Some("low"), false).ok().unwrap();
    assert_eq!(result.text, "ok");
}

#[test]
fn codex_identity_never_escapes_into_the_catalog_or_completion() {
    for value in ["fixture-workspace", "fixture-codex-grant"] {
        let raw = json!({"models":[{"slug":"fixture","display_name":value}]}).to_string();
        assert!(catalog(raw.as_bytes(), &codex_grant()).is_err());
        let access = codex_grant();
        let mut stream = stream::Stream::new(Diagnostics {
            access: &access,
            prompt: "",
        });
        assert!(stream.feed(sse(&completed(value)).as_bytes()).is_ok());
        assert!(stream.finish("fixture", None, false).is_err());
    }
}

#[tokio::test]
async fn http_failures_never_reach_the_success_body_handler() {
    async fn rejected(status: u16, mime: &str, body: Vec<u8>) -> Result<(), Error> {
        let reply = axum::http::Response::builder()
            .status(status)
            .header(CONTENT_TYPE, mime)
            .body(body)
            .unwrap();
        consume(reply.into(), JSON, diagnostics(), |_| {
            panic!("unexpected body")
        })
        .await
    }
    for (status, error) in [
        (401, Error::Unauthorized),
        (429, Error::Throttled),
        (403, Error::Unavailable),
        (503, Error::Unavailable),
        (302, Error::InferenceFailed),
        (400, Error::InferenceFailed),
        (500, Error::InferenceFailed),
    ] {
        assert_eq!(rejected(status, JSON, vec![1]).await, Err(error));
    }
    assert_eq!(
        rejected(200, EVENTS, vec![1]).await,
        Err(Error::InferenceFailed)
    );
    assert_eq!(
        rejected(200, JSON, vec![0; MAX_BYTES + 1]).await,
        Err(Error::InferenceFailed)
    );
}

#[tokio::test]
async fn http_failure_logs_include_provider_errors_without_credentials_or_content() {
    let headers = [
        ("authorization", "Bearer fixture-codex-grant"),
        ("cookie", "fixture-private-cookie"),
        ("set-cookie", "fixture-private-set-cookie"),
        ("x-api-key", "fixture-private-key"),
        ("chatgpt-account-id", "fixture-workspace"),
        ("x-fixture-private-header", "fixture-private-header-value"),
    ];
    let output = crate::tests::TestLog::start();
    let warmup = axum::http::Response::builder()
        .status(400)
        .body(r#"{"detail":"Invalid parameter"}"#)
        .unwrap();
    assert!(
        consume(warmup.into(), EVENTS, diagnostics(), |_| unreachable!())
            .await
            .is_err()
    );
    output.reset();
    for (expected, stage, detail, visible) in [
        (
            EVENTS,
            "responses",
            "Instructions are required",
            "Instructions are required",
        ),
        (
            EVENTS,
            "responses",
            "Bad value: fixture-private-prompt",
            "[redacted]",
        ),
        (
            JSON,
            "models",
            "Bearer fixture-private-header-value",
            "[redacted]",
        ),
        (JSON, "models", "Invalid fixture-grant", "[redacted]"),
    ] {
        let body = json!({
            "detail": detail,
            "error": {
                "code": "invalid_json_schema",
                "param": "text.format.schema",
                "message": detail,
            },
            "model": "fixture-private-model",
            "prompt": "fixture-private-prompt",
            "fixture-private-diagnostics": {
                "tokens": "fixture-private-tokens",
                "reason": "fixture-private-reason",
            },
        });
        let mut reply = axum::http::Response::builder()
            .status(400)
            .header(CONTENT_TYPE, JSON);
        for (name, value) in headers {
            reply = reply.header(name, value);
        }
        let reply = reply.body(body.to_string()).unwrap();
        assert_eq!(
            consume(reply.into(), expected, diagnostics(), |_| panic!(
                "unexpected body"
            ))
            .await,
            Err(Error::InferenceFailed)
        );

        let log = output.take();
        let has_field = |name, value| {
            log.split_ascii_whitespace()
                .filter_map(|field| field.split_once('='))
                .any(|(key, recorded)| key == name && recorded.trim_matches('"') == value)
        };
        assert!(
            has_field("stage", stage),
            "missing failure stage for {stage}"
        );
        assert!(has_field("status", "400"), "missing status for {stage}");
        assert!(has_field("content_type", "application/json"));
        assert!(has_field("code", "invalid_json_schema"));
        assert!(has_field("param", "text.format.schema"));
        assert!(log.contains(visible));
        for private in [
            "fixture-grant",
            "fixture-codex-grant",
            "fixture-private-model",
            "fixture-private-prompt",
            "fixture-private-diagnostics",
            "fixture-private-tokens",
            "fixture-private-reason",
        ]
        .into_iter()
        .chain(headers.into_iter().flat_map(|(name, value)| [name, value]))
        {
            assert!(
                !log.contains(private),
                "logged private fixture data: {private}"
            );
        }
    }

    // Some upstreams return errors over a successful HTTP exchange. Keep
    // actionable error text but drop any echoed output from a partial turn.
    for (body, detail) in [
        (
            r#"{"detail":"Instructions are required"}"#.to_owned(),
            "Instructions are required",
        ),
        (
            sse(&json!({"type":"response.failed","response":{
                "error":{"code":"provider_error","message":"fixture-private-answer"},
                "output":[{"type":"message","text":"fixture-private-answer"}]
            }})),
            "[redacted]",
        ),
    ] {
        let reply = axum::http::Response::builder()
            .header(CONTENT_TYPE, JSON)
            .header("x-request-id", "fixture-private-identifier")
            .body(body)
            .unwrap();
        let mut stream = stream::Stream::new(diagnostics());
        let result = consume(reply.into(), EVENTS, diagnostics(), |chunk| {
            stream.feed(chunk)
        })
        .await
        .and_then(|_| stream.finish("fixture", None, false));
        assert_eq!(result.err(), Some(Error::InferenceFailed));
        let log = output.take();
        assert!(log.contains("status=200") && log.contains(detail));
        assert!(!log.contains("fixture-private"));
    }
}

#[tokio::test]
async fn interrupted_transport_is_a_turn_failure() {
    use hyper::body::{Body, Bytes, Frame};
    use std::{
        io,
        pin::Pin,
        task::{Context, Poll},
    };

    struct Interrupted;

    impl Body for Interrupted {
        type Data = Bytes;
        type Error = io::Error;

        fn poll_frame(
            self: Pin<&mut Self>,
            _: &mut Context<'_>,
        ) -> Poll<Option<Result<Frame<Bytes>, io::Error>>> {
            Poll::Ready(Some(Err(io::Error::other("private transport diagnostic"))))
        }
    }

    let reply = axum::http::Response::builder()
        .header(CONTENT_TYPE, EVENTS)
        .body(reqwest::Body::wrap(Interrupted))
        .unwrap();
    assert_eq!(
        consume(reply.into(), EVENTS, diagnostics(), |_| panic!(
            "unexpected body"
        ))
        .await,
        Err(Error::InferenceFailed)
    );
}

fn completed(text: &str) -> Value {
    json!({"type":"response.completed","response":{
        "status":"completed","model":"fixture","reasoning":{"effort":"low"},
        "output":[
            {"type":"reasoning","summary":[{"text":"private"}]},
            {"type":"message","role":"assistant","status":"completed",
                "content":[{"type":"output_text","text":text}]}
        ]
    }})
}

fn fixture_chat() -> (Vec<InferenceMessage>, Vec<InferenceTool>) {
    let messages = [
        json!({"role":"system","content":"Instructions"}),
        json!({"role":"user","content":"Hi"}),
        json!({
            "role":"assistant",
            "content":"Checking",
            "tool_calls":[{"id":"call_1","name":"http","arguments":{"method":"GET","path":"/"}}]
        }),
        json!({"role":"tool","tool_call_id":"call_1","content":"HTTP 200"}),
    ]
    .into_iter()
    .map(|value| serde_json::from_value(value).unwrap())
    .collect();
    let tools = [json!({
        "name":"http",
        "description":"Fetch the assigned target.",
        "inputSchema":{"type":"object","properties":{"method":{"type":"string"}}}
    })]
    .into_iter()
    .map(|value| serde_json::from_value(value).unwrap())
    .collect();
    (messages, tools)
}

#[test]
fn chat_input_translates_messages_and_tools_for_both_grants() {
    let (messages, tools) = fixture_chat();
    let tool_json = json!([{
        "type":"function",
        "name":"http",
        "description":"Fetch the assigned target.",
        "parameters":{"type":"object","properties":{"method":{"type":"string"}}}
    }]);
    let body = chat_input(&grant(), "fixture", Some("low"), &messages, &tools)
        .ok()
        .unwrap();
    assert_eq!(
        body,
        json!({
            "model":"fixture",
            "instructions":"Instructions",
            "input":[
                {"role":"user","content":"Hi"},
                {"role":"assistant","content":"Checking"},
                {
                    "type":"function_call","call_id":"call_1","name":"http",
                    "arguments":"{\"method\":\"GET\",\"path\":\"/\"}"
                },
                {"type":"function_call_output","call_id":"call_1","output":"HTTP 200"}
            ],
            "tools":tool_json,
            "store":false,
            "stream":true,
            "include":["reasoning.encrypted_content"],
            "reasoning":{"effort":"low"}
        })
    );
    // Encrypted reasoning items replay verbatim before assistant output and calls.
    let mut with_reasoning = messages.clone();
    with_reasoning[2].reasoning_items = Some(vec![crate::tool_calling::InferenceReasoningItem {
        id: Some("rs_1".into()),
        encrypted_content: "gAAAAABopaque".into(),
    }]);
    let replay_body = chat_input(&grant(), "fixture", Some("low"), &with_reasoning, &tools)
        .ok()
        .unwrap();
    assert_eq!(
        replay_body["input"][1],
        json!({
            "id":"rs_1",
            "type":"reasoning",
            "summary":[],
            "encrypted_content":"gAAAAABopaque"
        })
    );
    assert_eq!(
        replay_body["input"][2],
        json!({"role":"assistant","content":"Checking"})
    );
    assert_eq!(replay_body["input"][3]["type"], "function_call");

    // Plaintext thinking belongs only to Chat Completions, not Responses input.
    let mut with_thinking = messages.clone();
    with_thinking[2].thinking = Some("plain thought".into());
    assert_eq!(
        chat_input(&grant(), "fixture", Some("low"), &with_thinking, &tools).err(),
        Some(Error::InvalidInput)
    );
    let body = chat_input(&codex_grant(), "fixture", None, &messages, &tools)
        .ok()
        .unwrap();
    assert_eq!(body["instructions"], "Instructions");
    assert_eq!(
        body["input"][0],
        json!({"role":"user","content":[{"type":"input_text","text":"Hi"}]})
    );
    assert_eq!(
        body["input"][1],
        json!({"role":"assistant","content":[{"type":"output_text","text":"Checking"}]})
    );
    assert_eq!(body["input"][2]["type"], "function_call");
    assert_eq!(body["tools"], tool_json);
    assert!(body.get("reasoning").is_none());

    for (mutated_messages, mutated_tools) in [
        (Vec::new(), tools.clone()),
        (messages.clone(), Vec::new()),
        (
            messages.clone(),
            [tools[0].clone(), tools[0].clone()].to_vec(),
        ),
        (messages[..3].to_vec(), tools.clone()),
    ] {
        assert_eq!(
            chat_input(
                &grant(),
                "fixture",
                Some("low"),
                &mutated_messages,
                &mutated_tools
            )
            .err(),
            Some(Error::InvalidInput)
        );
    }
    assert_eq!(
        chat_input(&grant(), "fixture", Some("low\n"), &messages, &tools).err(),
        Some(Error::InvalidInput)
    );
    assert_eq!(
        chat_input(&grant(), "bad:model", Some("low"), &messages, &tools).err(),
        Some(Error::InvalidInput)
    );
}

fn chat_completed(text: Option<&str>, calls: Value) -> Value {
    let mut output = vec![json!({"type":"reasoning","summary":[{"text":"private"}]})];
    if let Some(text) = text {
        output.push(json!({
            "type":"message","role":"assistant","status":"completed",
            "content":[{"type":"output_text","text":text}]
        }));
    }
    if let Some(calls) = calls.as_array() {
        output.extend(calls.iter().cloned());
    }
    json!({"type":"response.completed","response":{
        "status":"completed","model":"fixture","reasoning":{"effort":"low"},
        "output":output,
        "usage":{
            "input_tokens":40,"output_tokens":12,
            "input_tokens_details":{"cached_tokens":9,"cache_write_tokens":0},
            "output_tokens_details":{"reasoning_tokens":3}
        }
    }})
}

fn chat_call(id: &str, name: &str, arguments: &str) -> Value {
    json!({
        "type":"function_call","id":"fc_1","call_id":id,"name":name,
        "arguments":arguments,"status":"completed"
    })
}

#[test]
fn chat_completion_returns_validated_tool_calls_and_usage() {
    use std::collections::BTreeSet;

    let access = grant();
    let allowed: BTreeSet<&str> = ["http"].into_iter().collect();
    let call = chat_call("call_1", "http", r#"{"method":"GET","path":"/"}"#);
    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    stream
        .feed(sse(&chat_completed(Some("Checking."), json!([call]))).as_bytes())
        .unwrap();
    let result = stream
        .finish_chat("fixture", Some("low"), &allowed)
        .ok()
        .unwrap();
    assert_eq!(result.text, "Checking.");
    assert_eq!(result.input_tokens, Some(40));
    assert_eq!(result.output_tokens, Some(12));
    assert_eq!(result.cache_read_tokens, Some(9));
    assert_eq!(result.cache_write_tokens, Some(0));
    assert_eq!(result.reasoning_tokens, Some(3));
    let calls = result.tool_calls.unwrap();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].id, "call_1");
    assert_eq!(calls[0].name, "http");
    assert_eq!(calls[0].arguments["path"], json!("/"));

    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    stream
        .feed(
            sse(&chat_completed(
                None,
                json!([chat_call("call_2", "http", "")]),
            ))
            .as_bytes(),
        )
        .unwrap();
    let calls = stream
        .finish_chat("fixture", Some("low"), &allowed)
        .ok()
        .unwrap()
        .tool_calls
        .unwrap();
    assert_eq!(calls[0].arguments, json!({}));

    // 32 parallel function_call items alongside encrypted reasoning and multi-block output_text succeed.
    let batch_calls: Vec<Value> = (0..crate::tool_calling::MAX_TOOL_CALLS)
        .map(|i| chat_call(&format!("batch_{i}"), "http", r#"{"path":"/"}"#))
        .collect();
    let mut batch_event = chat_completed(Some("Part 1. "), json!(batch_calls));
    batch_event["response"]["output"][0] = json!({
        "type":"reasoning",
        "id":"rs_batch",
        "summary":[{"text":"private"}],
        "encrypted_content":"gAAAAABencrypted_state"
    });
    batch_event["response"]["output"][1]["content"] = json!([
        {"type":"output_text","text":"Part 1. "},
        {"type":"output_text","text":"Part 2."}
    ]);
    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    stream.feed(sse(&batch_event).as_bytes()).unwrap();
    let batch_result = stream
        .finish_chat("fixture", Some("low"), &allowed)
        .ok()
        .unwrap();
    assert_eq!(batch_result.text, "Part 1. Part 2.");
    assert_eq!(
        batch_result.reasoning_items,
        Some(vec![crate::tool_calling::InferenceReasoningItem {
            id: Some("rs_batch".into()),
            encrypted_content: "gAAAAABencrypted_state".into(),
        }])
    );
    assert_eq!(
        batch_result.tool_calls.unwrap().len(),
        crate::tool_calling::MAX_TOOL_CALLS
    );

    // Oversized encrypted reasoning is dropped gracefully without aborting the turn.
    let mut oversized_reasoning = chat_completed(Some("Still ok."), json!([]));
    oversized_reasoning["response"]["output"][0] = json!({
        "type":"reasoning",
        "id":"rs_big",
        "encrypted_content":"A".repeat(crate::tool_calling::MAX_ENCRYPTED_REASONING_BYTES + 1)
    });
    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    stream.feed(sse(&oversized_reasoning).as_bytes()).unwrap();
    let dropped = stream
        .finish_chat("fixture", Some("low"), &allowed)
        .ok()
        .unwrap();
    assert_eq!(dropped.text, "Still ok.");
    assert!(dropped.reasoning_items.is_none());

    // Secret echo inside encrypted_content or reasoning id fails closed.
    let mut leaked_reasoning = chat_completed(Some("ok"), json!([]));
    leaked_reasoning["response"]["output"][0] = json!({
        "type":"reasoning",
        "id":"rs_1",
        "encrypted_content":"prefix_fixture-grant_suffix"
    });
    let mut stream = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    stream.feed(sse(&leaked_reasoning).as_bytes()).unwrap();
    assert_eq!(
        stream.finish_chat("fixture", Some("low"), &allowed).err(),
        Some(Error::InferenceFailed)
    );
}

#[test]
fn chat_completion_rejects_invalid_or_unallowed_tool_calls() {
    use std::collections::BTreeSet;

    let access = grant();
    let allowed: BTreeSet<&str> = ["http"].into_iter().collect();
    let decode = |event: &Value| {
        let mut stream = stream::Stream::new(Diagnostics {
            access: &access,
            prompt: "",
        });
        stream.feed(sse(event).as_bytes())?;
        stream.finish_chat("fixture", Some("low"), &allowed)
    };

    let ok_call = chat_call("call_1", "http", "{}");
    let mut not_tool_free = stream::Stream::new(Diagnostics {
        access: &access,
        prompt: "",
    });
    not_tool_free
        .feed(sse(&chat_completed(Some("ok"), json!([ok_call]))).as_bytes())
        .unwrap();
    assert_eq!(
        not_tool_free.finish("fixture", Some("low"), false).err(),
        Some(Error::InferenceFailed)
    );

    for calls in [
        json!([chat_call("call_1", "other", "{}")]),
        json!([chat_call("call_1", "http", "[]")]),
        json!([chat_call("call_1", "http", "private")]),
        json!([chat_call("bad id", "http", "{}")]),
        json!([chat_call("fixture-grant", "http", "{}")]),
        json!([chat_call("call_1", "http", r#"{"echo":"fixture-grant"}"#)]),
        json!([ok_call, ok_call]),
        json!(
            (0..=crate::tool_calling::MAX_TOOL_CALLS)
                .map(|i| chat_call(&format!("call_{i}"), "http", "{}"))
                .collect::<Vec<_>>()
        ),
        json!([{ "type":"function_call","call_id":"call_1","name":"http","arguments":"{}","status":"in_progress" }]),
    ] {
        let event = chat_completed(Some("ok"), calls);
        assert_eq!(decode(&event).err(), Some(Error::InferenceFailed));
    }
    assert_eq!(
        decode(&chat_completed(Some("fixture-grant"), json!([]))).err(),
        Some(Error::InferenceFailed)
    );
    assert_eq!(
        decode(&chat_completed(None, json!([]))).err(),
        Some(Error::InferenceFailed)
    );
    let mut refusal_event = chat_completed(Some("ok"), json!([]));
    refusal_event["response"]["output"][1]["content"] = json!([{"type":"refusal","refusal":"no"}]);
    assert_eq!(decode(&refusal_event).err(), Some(Error::InferenceFailed));
}

fn sse(event: &Value) -> String {
    format!("data: {event}\n\n")
}

fn decode(bytes: &[u8], structured: bool) -> Result<Completion, Error> {
    let mut stream = stream::Stream::new(diagnostics());
    stream.feed(bytes)?;
    stream.finish("fixture", Some("low"), structured)
}

#[test]
fn split_records_return_only_terminal_text_and_measured_usage() {
    let text = "  text €24.\n";
    let mut event = completed(text);
    event["response"]["usage"] = json!({
        "input_tokens":40,"output_tokens":12,
        "input_tokens_details":{"cached_tokens":9,"cache_write_tokens":0},
        "output_tokens_details":{"reasoning_tokens":3},
    });
    let mut stream = stream::Stream::new(diagnostics());
    let bytes = format!(
        "\u{feff}:comment\r\n\r\ndata: {{\"type\":\"response.output_text.delta\",\r\ndata: \"delta\":\"private\"}}\r\n\r\nevent: response.completed\r\ndata: {event}\r\n\r\ndata: [DONE]\n\n"
    );
    for byte in bytes.as_bytes().chunks(1) {
        assert!(stream.feed(byte).is_ok());
    }
    let response = stream.finish("fixture", Some("low"), false).ok().unwrap();
    assert_eq!(response.text, text);
    assert_eq!(response.input_tokens, Some(40));
    assert_eq!(response.output_tokens, Some(12));
    assert_eq!(response.cache_read_tokens, Some(9));
    assert_eq!(response.cache_write_tokens, Some(0));
    assert_eq!(response.reasoning_tokens, Some(3));
    let decision = r#"{"answer":true}"#;
    let result = decode(sse(&completed(decision)).as_bytes(), true)
        .ok()
        .unwrap();
    assert_eq!(result.text, decision);
    assert_eq!(result.input_tokens, None);
    assert_eq!(result.cache_read_tokens, None);
}

#[tokio::test]
async fn successful_http_stream_requires_a_clean_end() {
    let completed = sse(&completed("ok"));
    for (tail, expected) in [
        ("", true),
        ("data: {", false),
        ("event: error\ndata: [DONE]\n\n", false),
    ] {
        let reply = axum::http::Response::builder()
            .header(CONTENT_TYPE, "text/event-stream; charset=UTF-8")
            .body(format!("{completed}{tail}"))
            .unwrap();
        let mut stream = stream::Stream::new(diagnostics());
        let result = consume(reply.into(), EVENTS, diagnostics(), |chunk| {
            stream.feed(chunk)
        })
        .await
        .and_then(|_| stream.finish("fixture", None, false));
        assert_eq!(result.is_ok(), expected);
    }
}

#[test]
fn streaming_errors_never_return_partial_output() {
    let delta = sse(&json!({"type":"response.output_text.delta","delta":"private"}));
    for (code, expected) in [
        (
            "subscription_sharing_usage_limit_exceeded",
            Error::Throttled,
        ),
        ("subscription_sharing_usage_unavailable", Error::Unavailable),
        ("subscription_sharing_invalid_user", Error::Unauthorized),
        ("provider_error", Error::InferenceFailed),
    ] {
        for event in [
            json!({"type":"error","code":code,"message":"private"}),
            json!({"type":"response.failed","response":{"error":{"code":code}}}),
        ] {
            assert_eq!(
                decode((delta.clone() + &sse(&event)).as_bytes(), false).err(),
                Some(expected)
            );
        }
    }
    let ok = sse(&completed("text"));
    for bad in [
        delta,
        "data: [DONE]\n\n".into(),
        "data: {\"type\":\"response.incomplete\"}\n\n".into(),
        format!("event: response.failed\n{ok}"),
        format!("{ok}{ok}"),
        format!("{ok}data: {{"),
        format!("{ok}data: {{\"type\":\"error\"}}\n\n"),
        ok.trim_end().to_owned(),
        "data: {\"type\":\"delta\"}\n\n".repeat(8192) + &ok,
        "x".repeat(crate::tool_calling::MAX_PLAN_FRAME_BYTES + 1),
    ] {
        assert_eq!(
            decode(bad.as_bytes(), false).err(),
            Some(Error::InferenceFailed)
        );
    }
    assert!(decode(b"data:\xff\n\n", false).is_err());
}

#[test]
fn rejects_tool_calls_ambiguous_selection_and_invalid_counters() {
    let message = completed("ok")["response"]["output"][1].clone();
    for (field, value) in [
        ("status", json!("incomplete")),
        ("error", json!({"code":"provider_error"})),
        ("incomplete_details", json!({"reason":"max_output_tokens"})),
        ("model", json!("different")),
        ("reasoning", json!({"effort":"high"})),
        ("output", json!([message, message])),
        ("output", json!([message,{"type":"function_call"}])),
        ("output", json!([{"type":"reasoning"}])),
        ("usage", json!({"input_tokens":9007199254740992_u64})),
        (
            "usage",
            json!({"input_tokens":10,"input_tokens_details":{"cached_tokens":8,"cache_write_tokens":3}}),
        ),
        (
            "usage",
            json!({"output_tokens":1,"output_tokens_details":{"reasoning_tokens":2}}),
        ),
        ("usage", json!({"input_tokens":-1})),
    ] {
        let mut event = completed("ok");
        event["response"][field] = value;
        assert_eq!(
            decode(sse(&event).as_bytes(), false).err(),
            Some(Error::InferenceFailed)
        );
    }
}

#[test]
fn rejects_oversize_text_bad_decisions_and_grant_echoes() {
    let plain = |text: &str| decode(sse(&completed(text)).as_bytes(), false);
    assert!(plain(&"é".repeat(32768)).is_ok());
    assert!(plain(&"é".repeat(32769)).is_err());
    assert!(plain("echo fixture-grant").is_err());
    for text in ["[]", "123", r#""choice""#] {
        assert!(decode(sse(&completed(text)).as_bytes(), true).is_ok());
    }
    for text in [
        "invalid",
        r#"{"echo":"fixture\u002dgrant"}"#,
        &format!("{:>4097}", "{}"),
    ] {
        assert!(decode(sse(&completed(text)).as_bytes(), true).is_err());
    }
}

#[test]
fn diagnostic_fields_preserve_provider_errors_and_mask_each_turn() {
    let access = codex_grant();
    let conversation = json!({
        "message":"Hi ☃", "history":[{"user":"a b c","assistant":"short\nreply"},{"user":"The pin is 1234 today","assistant":"OK"}]
    });
    let prompt = format!("Static instructions and examples\n{conversation}");
    let diag = Diagnostics {
        access: &access,
        prompt: &prompt,
    };
    for value in [
        "Invalid value 'Hi ☃'",
        "Invalid value 1234",
        "Rejected a b c",
        "echo: short",
        "excess reply",
        "Token fixture-codex-grant",
        "FIXTURE-CODEX-GRANT",
        "ENTRY FIXTURE-WORKSPACE",
        "fixture-workspace",
        "Bearer confidential",
        "Authorization: Basic other",
        "cookie=session",
        "refresh_token=secret",
        "x-api-key: hidden",
        "first\nother",
        "eyJhbGciOi.test.signature",
    ] {
        assert_eq!(diag.clean(value), "[redacted]");
    }
    for value in [
        "Invalid schema for response_format 'decision'",
        "Instructions are required",
        "invalid_request_error",
        "text.format.schema",
        "application/json",
    ] {
        assert_eq!(diag.clean(value), value);
    }
}

#[tokio::test]
async fn alternate_response_types_still_require_a_complete_validated_answer() {
    async fn result(mime: Option<&str>, body: String) -> Result<Completion, Error> {
        let mut reply = axum::http::Response::builder();
        if let Some(mime) = mime {
            reply = reply.header(CONTENT_TYPE, mime);
        }
        let mut stream = stream::Stream::new(diagnostics());
        consume(
            reply.body(body).unwrap().into(),
            EVENTS,
            diagnostics(),
            |chunk| {
                for byte in chunk.chunks(1) {
                    stream.feed(byte)?;
                }
                Ok(())
            },
        )
        .await?;
        stream.finish("fixture", Some("low"), true)
    }
    let text = r#"{"text":"Hi","action":"none"}"#;
    let event = completed(text);
    let response = &event["response"];
    for (mime, body) in [
        (Some("text/plain; charset=UTF-8"), sse(&event)),
        (Some("application/octet-stream"), sse(&event)),
        (None, sse(&event)),
        (Some(JSON), sse(&event)),
        (Some(JSON), serde_json::to_string_pretty(response).unwrap()),
        (Some(JSON), event.to_string()),
        (Some(JSON), format!("\u{feff}\r\n\n {response}")),
    ] {
        assert_eq!(result(mime, body).await.ok().unwrap().text, text);
    }
    let limited = json!({"error":{"code":"rate_limit_exceeded","message":"Slow down"}});
    assert_eq!(
        result(Some(JSON), limited.to_string()).await.err(),
        Some(Error::Throttled)
    );
    let mut wrong = response.clone();
    wrong["model"] = "other".into();
    for (mime, body) in [
        ("text/html", sse(&event)),
        ("text/plain", "Login required".to_owned()),
        (
            JSON,
            json!({"detail":"Instructions are required"}).to_string(),
        ),
        (JSON, wrong.to_string()),
        (JSON, format!("{response}{response}")),
        (JSON, format!("{response}garbage")),
        (JSON, completed("fixture-grant").to_string()),
        (JSON, json!({"output_text":"unverified"}).to_string()),
        (
            JSON,
            "{".to_owned() + &" ".repeat(crate::tool_calling::MAX_PLAN_FRAME_BYTES),
        ),
    ] {
        assert_eq!(
            result(Some(mime), body).await.err(),
            Some(Error::InferenceFailed)
        );
    }
}

#[test]
fn response_envelopes_reject_conflicting_completion_and_error_markers() {
    for name in ["error", "detail"] {
        let mut event = completed("ok");
        event[name] = json!({"code":"bad_request"});
        assert!(decode(sse(&event).as_bytes(), false).is_err());
        assert!(decode(event.to_string().as_bytes(), false).is_err());
    }
    let raw = completed("ok")["response"].to_string();
    for extra in [
        r#""type":"response.created","#,
        r#""type":"error","type":"response.completed","#,
        r#""error":{"code":"failure"},"error":null,"#,
        r#""type":null,"#,
    ] {
        let mixed = raw.replacen('{', &format!("{{{extra}"), 1);
        assert!(decode(mixed.as_bytes(), false).is_err());
    }
}
