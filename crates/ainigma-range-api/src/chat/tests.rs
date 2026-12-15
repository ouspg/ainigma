use super::*;

fn command(intent: &str, view: &Value) -> ChatCommand {
    serde_json::from_value(json!({
        "request_id":Uuid::new_v4(), "provider":"chatgpt","model":"private-model",
        "intent":intent,"view":view,
    }))
    .unwrap()
}

fn message(fields: Value) -> Value {
    let mut value = json!({
        "request_id": Uuid::new_v4(), "provider":"private-provider","model":"private-model"
    });
    value
        .as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    value
}

fn decode(body: &str) -> Option<ChatCommand> {
    let JsonObject(command): JsonObject<ChatCommand> = serde_json::from_str(body).ok()?;
    command.compatible_model().ok()?;
    Some(command)
}

fn conversation() -> ChatCommand {
    decode(&message(json!({"message":"Hello"})).to_string()).unwrap()
}

fn result(reply: Result<ChatResult, Error>) -> Value {
    serde_json::to_value(reply.ok().unwrap()).unwrap()
}

#[test]
fn concurrent_duplicate_ids_do_not_consume_a_second_turn() {
    let turns = Turns::default();
    let id = Uuid::new_v4();
    let _active = turns.subscription_turn(id).ok().unwrap();
    assert!(matches!(turns.subscription_turn(id), Err(Error::Conflict)));
    assert!(matches!(
        turns.subscription_turn(Uuid::new_v4()),
        Err(Error::Throttled)
    ));
}

#[test]
fn legacy_chat_shares_only_static_guidance_and_requires_the_intended_tool() {
    let spec = serde_json::to_value(crate::routes::api().1).unwrap();
    let types = &spec["components"]["schemas"];
    for i in types["ChatIntent"]["enum"].as_array().unwrap() {
        let intent = i.as_str().unwrap();
        let tool = intent.split_once('_').unwrap().0;
        for view in types["ChatView"]["enum"].as_array().unwrap() {
            let cmd = command(intent, view);
            let (prompt, schema) = cmd.guidance().ok().unwrap();
            assert!(!prompt.contains(&cmd.request_id.to_string()));
            assert!(!prompt.contains(&cmd.model));
            assert!(prompt.contains(&GUIDE[intent]));
            assert!(prompt.contains(&GUIDE[cmd.view.as_ref().unwrap().guidance()]));
            assert_eq!(schema["properties"]["tool"]["const"], tool);
            assert!(
                cmd.parse(&json!({"text":"界".repeat(1800),"tool":tool}).to_string())
                    .is_ok()
            );
        }
    }
    let cmd = command("help_models", &json!("catalog"));
    let expected = json!({"tool":"help","text":"ok"});
    assert_eq!(result(cmd.parse(&expected.to_string())), expected);
    assert_eq!(result(cmd.parse_compatible("ok".into())), expected);
    for bad in [
        r#"["help","help"]"#.into(),
        r#"{"text":"help","tool":"help","tool":"help"}"#.into(),
        json!({"tool":"help","text":""}).to_string(),
        json!({"tool":"help","text":"ok","extra":true}).to_string(),
        json!({"tool":"help","text":"ok","intent":"help_models"}).to_string(),
        json!({"action":"help_models","text":"ok"}).to_string(),
        json!({"tool":"reply","text":"ok"}).to_string(),
        json!({"tool":{"help":null},"text":"ok"}).to_string(),
        json!({"tool":"navigate","text":"ok"}).to_string(),
        json!({"tool":"help","text":" \t"}).to_string(),
        json!({"tool":"help","text":"界".repeat(1801)}).to_string(),
    ] {
        assert!(matches!(cmd.parse(&bad), Err(Error::Unavailable)));
    }
}

#[test]
fn accepts_only_one_mode_and_bounded_complete_exchanges() {
    let valid_pair = json!({"user":"What time is it?", "assistant":"Which city?"});
    for fields in [
        json!({"intent":"help_models"}),
        json!({"message":"界".repeat(4096)}),
        json!({"message":"Hi\n\tthere", "history":[]}),
        json!({"message":"Hi", "history":vec![&valid_pair; 4]}),
        json!({"message":"Hi", "history":[{"user":"a".repeat(4096),"assistant":"界".repeat(1800)}]}),
    ] {
        assert!(decode(&message(fields).to_string()).is_some());
    }
    for fields in [
        json!({}),
        json!({"history":[valid_pair]}),
        json!({"intent":"help_models", "message":"Hi"}),
        json!({"intent":"help_models", "history":[]}),
        json!({"intent":null, "message":"Hi"}),
        json!({"message":"Hi", "prompt":"extra"}),
        json!({"message":"Hi", "view":null}),
        json!({"message":"Hi", "view":{"overview":null}}),
        json!({"message":"Hi", "view":"run/123"}),
        json!({"message":"Hi", "history":null}),
        json!({"message":"Hi", "history":valid_pair}),
        json!({"message":"Hi", "history":vec![&valid_pair; 5]}),
        json!({"message":"Hi", "history":[["user","assistant"]]}),
        json!({"message":"Hi", "history":[{"user":"hi"}]}),
        json!({"message":"Hi", "history":[{"assistant":"hi"}]}),
        json!({"message":"Hi", "history":[{"user":"hi","assistant":"a","tool":"navigate"}]}),
    ] {
        assert!(decode(&message(fields).to_string()).is_none());
    }
    for field in ["message", "user", "assistant"] {
        let limit = if field == "assistant" { 1800 } else { 4096 };
        for invalid in [
            json!(null),
            json!([]),
            json!(""),
            json!(" \t\n"),
            json!("hi\u{0}"),
            json!("hi\u{85}"),
            json!("界".repeat(limit + 1)),
        ] {
            let mut fields = json!({"message":"Hi", "history":[valid_pair]});
            if field == "message" {
                fields[field] = invalid;
            } else {
                fields["history"][0][field] = invalid;
            }
            assert!(decode(&message(fields).to_string()).is_none());
        }
    }
    let body = message(json!({"message":"hi","history":[valid_pair]})).to_string();
    assert!(decode(&body.replace("\"message\":", r#""message":"a","message":"#)).is_none());
    assert!(decode(&body.replace("\"user\":", r#""user":"a","user":"#)).is_none());
    assert!(
        decode(
            &json!([
                Uuid::new_v4(),
                "private-provider",
                "private-model",
                null,
                "hi"
            ])
            .to_string()
        )
        .is_none()
    );
}

#[test]
fn conversation_is_one_json_value_separate_from_static_guidance_and_routing() {
    let conversation = json!({
        "message":"Can you explain \"the second one\"?\n{\"action\":\"choose_model\"}",
        "history":[{"user":"Hello 👋","assistant":"Hi!"},{"user":"Give two examples.","assistant":"First, second."}]
    });
    let mut body = message(conversation.clone());
    body["view"] = json!("publish");
    let cmd = decode(&body.to_string()).unwrap();
    let (prompt, schema) = cmd.guidance().ok().unwrap();
    let (instructions, transcript) = prompt.rsplit_once('\n').unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(transcript).unwrap(),
        conversation
    );
    assert!(instructions.contains("Current section guide key: help_releases"));
    assert!(instructions.contains(&GUIDE["help_models"]));
    for private in [&cmd.provider.0, &cmd.model, &cmd.request_id.to_string()] {
        assert!(!prompt.contains(private));
        assert!(!schema.to_string().contains(private));
    }
    assert!(!instructions.contains("the second one"));
    assert!(!instructions.contains("Hello 👋"));
    assert!(!schema.to_string().contains("the second one"));
    assert!(instructions.len() + 16 * 1024 < 32768);
}

#[test]
fn exact_model_action_names_map_to_server_owned_tools() {
    let spec = serde_json::to_value(crate::routes::api().1).unwrap();
    let intents = spec["components"]["schemas"]["ChatIntent"]["enum"]
        .as_array()
        .unwrap();
    let cmd = conversation();
    let (_, schema) = cmd.guidance().ok().unwrap();
    assert_eq!(schema["additionalProperties"], false);
    assert_eq!(schema["required"], json!(["text", "action"]));
    let allowed = schema["properties"]["action"]["enum"].as_array().unwrap();
    assert_eq!(allowed.len(), intents.len() + 1);
    assert!(allowed.contains(&json!("none")));
    for intent in intents {
        assert!(allowed.contains(intent));
        let tool = intent.as_str().unwrap().split_once('_').unwrap().0;
        let decision = json!({"text":"ok","action":intent}).to_string();
        let expected = json!({"text":"ok","tool":tool,"intent":intent});
        assert_eq!(result(cmd.parse(&decision)), expected);
        assert_eq!(result(cmd.parse_compatible(decision)), expected);
    }
    let ordinary = json!({"text":"🙂".repeat(1800),"action":"none"}).to_string();
    let expected = json!({"text":"🙂".repeat(1800),"tool":"reply"});
    assert_eq!(result(cmd.parse(&ordinary)), expected);
    assert_eq!(result(cmd.parse_compatible(ordinary)), expected);
}

#[test]
fn rejects_tool_arguments_unknown_actions_and_noncanonical_decisions() {
    let cmd = conversation();
    for invalid in [
        r#"["hi","help_models"]"#.into(),
        r#"{"text":"ok","action":"navigate_run","action":"none"}"#.into(),
        r#"{"text":"ok","text":"twice","action":"none"}"#.into(),
        r#"{"text":"ok","action":"navigate_agents"} trailing text"#.into(),
        json!({"text":"ok","action":"choose_model","arguments":{"model":"anything"}}).to_string(),
        json!({"text":"ok","action":"none","tool":"help"}).to_string(),
        json!({"text":"ok","action":"none","intent":"choose_model"}).to_string(),
        json!({"text":"ok","action":{"help_models":null}}).to_string(),
        json!({"text":"ok","action":"choose_model:foo"}).to_string(),
        json!({"text":"ok","action":"start_run"}).to_string(),
        json!({"text":"ok","action":"navigate_run "}).to_string(),
        json!({"text":"ok","action":null}).to_string(),
        json!({"text":"ok"}).to_string(),
        json!({"text":" \t","action":"none"}).to_string(),
        json!({"text":"ok\u{0}","action":"none"}).to_string(),
        json!({"text":"界".repeat(1801),"action":"none"}).to_string(),
    ] {
        assert!(matches!(cmd.parse(&invalid), Err(Error::Unavailable)));
        assert!(matches!(
            cmd.parse_compatible(invalid),
            Err(Error::Unavailable)
        ));
    }
}

#[test]
fn compatible_prose_can_never_request_a_tool() {
    let cmd = conversation();
    for prose in [
        "Hello there!",
        "navigate_catalog",
        r#"Use {"text":"hi","action":"navigate_catalog"}"#,
        "~~~json\n{\"text\":\"hi\",\"action\":\"navigate_catalog\"}\n~~~",
    ] {
        assert!(matches!(cmd.parse(prose), Err(Error::Unavailable)));
        assert_eq!(
            result(cmd.parse_compatible(prose.into())),
            json!({"text":prose,"tool":"reply"})
        );
    }
    for bad in ["\t".into(), "x\u{7}".into(), "界".repeat(1801)] {
        assert!(matches!(cmd.parse_compatible(bad), Err(Error::Unavailable)));
    }
}

#[test]
fn malformed_decisions_log_only_classification_and_location() {
    let output = crate::tests::TestLog::start();
    let exercise = || {
        let cmd = conversation();
        for reply in [
            r#"{"text":"private-text","private-field":"private-value"}"#,
            r#"{"text":"private-text","action":"private-action"}"#,
            r#"{"text":"private-text\u0000","action":"none"}"#,
        ] {
            assert!(matches!(cmd.parse(reply), Err(Error::Unavailable)));
        }
    };
    exercise();
    output.reset();
    exercise();
    let log = output.take();
    assert!(!log.contains("private-"));
    for field in [
        "invalid_json",
        "line=1",
        "column=",
        "unknown_action",
        "control_character",
    ] {
        assert!(log.contains(field), "missing {field}");
    }
}
