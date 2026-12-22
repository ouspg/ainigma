use serde_json::{Value, json};

use super::*;

fn entry() -> Entry {
    serde_json::from_value(json!({
        "profile":"test", "name":"Test", "base_url":"https://provider.example/v1",
        "models":["model"], "efforts":{}, "revision":Uuid::new_v4(),
    }))
    .unwrap()
}

fn command(value: Value) -> Result<CompatibleCommand, serde_json::Error> {
    serde_json::from_value(value)
}

#[test]
fn legacy_entries_and_credentials_keep_their_storage_shape_and_get_public_defaults() {
    let entry = entry();
    assert!(entry.valid());
    let stored = json!({"base_url":entry.base_url, "api_key":null});
    let credential = Credential::decode(&stored.to_string(), &entry)
        .ok()
        .unwrap();
    assert_eq!(serde_json::to_value(credential).unwrap(), stored);
    assert_eq!(
        serde_json::to_value(&entry).unwrap(),
        json!({
            "profile":"test","name":"Test","base_url":entry.base_url,"models":["model"],"efforts":{}
        })
    );
    let public = serde_json::to_value(catalog(vec![entry])).unwrap();
    assert_eq!(public["profiles"][0]["connection"], json!({}));
    assert_eq!(public["profiles"][0]["header_names"], json!([]));
    assert_eq!(public["endpoints"][0]["models"][0]["defaults"], json!({}));

    let CompatibleCommand::Create {
        base_url,
        connection,
        headers,
        ..
    } = command(json!({"action":"create","profile":"test","name":"Test"})).unwrap()
    else {
        panic!()
    };
    assert_eq!(base_url, "https://api.openai.com/v1");
    assert!(connection.is_empty());
    assert!(headers.is_empty());
}

#[test]
fn header_patches_are_case_insensitive_and_keep_values_out_of_metadata() {
    let mut entry = entry();
    entry.header_names = vec!["x-drop".into(), "x-keep".into()];
    let stored = json!({
        "base_url":entry.base_url, "api_key":"test-key",
        "headers":{"x-drop":"old-secret","x-keep":"retained-secret"}
    });
    let mut credential = Credential::decode(&stored.to_string(), &entry)
        .ok()
        .unwrap();
    let CompatibleCommand::ConfigureEndpoint {
        headers,
        connection,
        ..
    } = command(json!({
        "action":"configure_endpoint","profile":"test","name":"My provider",
        "connection":{"org_id":"org-123","project_id":"proj_B"},
        "headers":{"X-dROP":null,"X-Add":"new-secret"}
    }))
    .unwrap()
    else {
        panic!()
    };
    credential.patch_headers(headers).ok().unwrap();
    entry.header_names = credential.headers.keys().cloned().collect();
    entry.connection = connection.unwrap();
    assert!(entry.valid());
    assert!(credential.api_key.as_deref() == Some("test-key"));
    assert!(credential.headers["x-keep"] == "retained-secret");
    assert!(credential.headers["x-add"] == "new-secret");
    assert_eq!(entry.header_names, ["x-add", "x-keep"]);
    let public = serde_json::to_value(catalog(vec![entry.clone()])).unwrap();
    assert_eq!(
        public["profiles"][0],
        json!({
            "id":"test","base_url":entry.base_url,"connection":{"org_id":"org-123","project_id":"proj_B"},
            "header_names":["x-add","x-keep"],"revision":entry.revision
        })
    );
    assert!(!public.to_string().contains("secret"));
    let encoded = credential.encode().ok().unwrap();
    assert!(Credential::decode(&encoded, &entry).is_ok());
    entry.header_names.clear();
    assert!(Credential::decode(&encoded, &entry).is_err());
    entry.header_names = credential.headers.keys().cloned().collect();
    entry.base_url = "https://different.example".into();
    assert!(Credential::decode(&encoded, &entry).is_err());
}

#[test]
fn header_names_cannot_override_transport_routing_or_managed_headers() {
    for name in [
        "",
        "x_space",
        "X Title",
        "x:invalid",
        "x\r\nheader",
        "-bad",
        &"x".repeat(65),
        "AuthorIZation",
        "OpenAI-Organization",
        "OpenAI-Project",
        "Host",
        "Proxy-Authorization",
        "Proxy-Connection",
        "Content-Type",
        "Content-Length",
        "Transfer-Encoding",
        "Connection",
        "Upgrade",
        "TE",
        "Forwarded",
        "X-Forwarded-Host",
        "X-Original-URL",
        "X-Rewrite-Url",
        "X-HTTP-Method-Override",
        "cookie",
        "Expect",
        "Trailer",
        "Accept-Encoding",
    ] {
        assert!(
            command(json!({
                "action":"create","profile":"test","name":"Test","headers":{name:"value"}
            }))
            .is_err(),
            "{name}"
        );
    }
    for raw in [
        r#"{"x-key":"one","X-Key":"two"}"#,
        r#"{"x-key":"one","x-key":"two"}"#,
    ] {
        let raw =
            format!(r#"{{"action":"create","profile":"test","name":"Test","headers":{raw}}}"#);
        assert!(serde_json::from_str::<CompatibleCommand>(&raw).is_err());
    }
}

#[test]
fn enforce_final_header_and_encoded_credential_size_limits() {
    let mut credential = Credential {
        base_url: default_base(),
        api_key: None,
        headers: BTreeMap::new(),
    };
    for value in [
        "",
        " leading",
        "trailing ",
        "a\tb",
        "a\nb",
        "é",
        &"x".repeat(2049),
    ] {
        credential.headers.insert("x-key".into(), value.into());
        assert!(credential.encode().is_err());
    }
    credential.headers = (0..16)
        .map(|i| (format!("x-{i}"), "key token".into()))
        .collect();
    assert!(credential.encode().is_ok());
    credential.headers.insert("another".into(), "token".into());
    assert!(credential.encode().is_err());
    credential.headers = (0..4)
        .map(|i| (format!("x-{i}"), "x".repeat(2045)))
        .collect();
    assert!(credential.encode().is_ok());
    credential.headers.get_mut("x-1").unwrap().push('x');
    assert!(credential.encode().is_err());
    credential.headers = (0..4)
        .map(|i| (format!("x-{i}"), "\\".repeat(2045)))
        .collect();
    assert!(credential.validate().is_ok());
    assert!(credential.encode().is_err());
}

#[test]
fn only_named_typed_objects_can_configure_endpoints_and_generation() {
    for settings in [
        json!({"connection":[]}),
        json!({"connection":null}),
        json!({"connection":{"org_id":null}}),
        json!({"connection":{"base_url":"https://override.example"}}),
        json!({"headers":{"x-key":null}}),
    ] {
        let mut create = json!({"action":"create","name":"Test","profile":"test"});
        create
            .as_object_mut()
            .unwrap()
            .extend(settings.as_object().unwrap().clone());
        assert!(command(create).is_err());
    }
    for update in [
        json!({"api_key":"no"}),
        json!({"base_url":"https://override.example"}),
    ] {
        let mut configure = json!({"action":"configure_endpoint","name":"Test","profile":"test"});
        configure
            .as_object_mut()
            .unwrap()
            .extend(update.as_object().unwrap().clone());
        assert!(command(configure).is_err());
    }
    for defaults in [
        json!([]),
        json!(null),
        json!({"max_tokens":null}),
        json!({"verbosity":{"high":null}}),
        json!({"service_tier":"unknown"}),
        json!({"model":"other"}),
        json!({"stream":true}),
        json!({"tools":[]}),
        json!({"messages":[]}),
        json!({"n":2}),
        json!({"stop":"END"}),
        json!({"logit_bias":{"42":"1"}}),
        json!({"temperature":"1.0"}),
    ] {
        assert!(command(json!({
            "action":"configure_model","profile":"test","model":"model","efforts":[],"defaults":defaults
        })).is_err(), "{defaults}");
    }
    for invalid_id in ["", "org/name", "a b", "a\nb", "-org", &"a".repeat(129)] {
        assert!(
            !ConnectionSettings {
                org_id: Some(invalid_id.into()),
                project_id: None
            }
            .valid()
        );
    }
}

#[test]
fn model_defaults_are_bounded_and_consistent_with_supported_efforts() {
    for invalid in [
        json!({"reasoning_effort":"high"}),
        json!({"max_tokens":0}),
        json!({"max_completion_tokens":131073}),
        json!({"max_tokens":1,"max_completion_tokens":1}),
        json!({"top_p":-0.1}),
        json!({"temperature":2.1}),
        json!({"frequency_penalty":-2.1}),
        json!({"presence_penalty":2.1}),
        json!({"seed":-9007199254740992_i64}),
        json!({"stop":[]}),
        json!({"stop":[""]}),
        json!({"stop":["a","b","c","d","e"]}),
        json!({"stop":["x".repeat(257)]}),
        json!({"stop":["\0"]}),
        json!({"logit_bias":{}}),
        json!({"logit_bias":{"01":0}}),
        json!({"logit_bias":{"-1":1}}),
        json!({"logit_bias":{"4294967296":1}}),
        json!({"logit_bias":{"1":-101}}),
        json!({"logit_bias":(0..129).map(|i| (i.to_string(),1)).collect::<BTreeMap<_,_>>()}),
        json!({"top_logprobs":0}),
        json!({"logprobs":false,"top_logprobs":1}),
        json!({"logprobs":true,"top_logprobs":21}),
        json!({"prompt_cache_key":" "}),
        json!({"prompt_cache_key":"x".repeat(65)}),
    ] {
        let defaults: ModelDefaults = serde_json::from_value(invalid.clone()).unwrap();
        assert!(!defaults.valid(&["low".into()]), "{invalid}");
    }
    let valid: ModelDefaults = serde_json::from_value(json!({
        "max_completion_tokens":131072, "temperature":0, "top_p":1, "frequency_penalty":-2,
        "presence_penalty":2, "seed":9007199254740991_i64, "logit_bias":{"0":-100,"4294967295":100},
        "logprobs":true, "top_logprobs":20, "stop":["\n"]
    }))
    .unwrap();
    assert!(valid.valid(&[]));
    assert_eq!(
        serde_json::to_value(valid.request(None)).unwrap()["max_completion_tokens"],
        131072
    );
}

#[test]
fn omitted_model_defaults_preserve_and_empty_defaults_clear() {
    let mut entry = entry();
    let initial = json!({"reasoning_effort":"low","max_tokens":7});
    let settings = serde_json::from_value(initial.clone()).unwrap();
    entry
        .configure_model("model".into(), vec!["low".into()], Some(settings))
        .ok()
        .unwrap();
    entry
        .configure_model("model".into(), vec!["low".into(), "high".into()], None)
        .ok()
        .unwrap();
    assert_eq!(
        serde_json::to_value(&entry).unwrap()["model_defaults"]["model"],
        initial
    );
    assert!(
        entry
            .clone()
            .configure_model("model".into(), vec!["high".into()], None)
            .is_err()
    );
    assert!(
        entry
            .clone()
            .configure_model("other".into(), vec![], None)
            .is_err()
    );
    assert!(
        entry
            .clone()
            .configure_model("model".into(), vec!["low".into(), "low".into()], None)
            .is_err()
    );
    entry
        .configure_model("model".into(), vec![], Some(ModelDefaults::default()))
        .ok()
        .unwrap();
    assert!(entry.model_defaults.is_empty());
    assert!(entry.efforts.is_empty());
}

#[test]
fn connection_edits_distinguish_omission_reset_and_invalid_null() {
    let mut edit = json!({"action":"configure_endpoint","profile":"test","name":"Edited"});
    assert!(matches!(
        command(edit.clone()),
        Ok(CompatibleCommand::ConfigureEndpoint {
            connection: None,
            ..
        })
    ));
    edit["connection"] = json!({});
    assert!(matches!(
        command(edit.clone()),
        Ok(CompatibleCommand::ConfigureEndpoint { connection: Some(settings), .. }) if settings.is_empty()
    ));
    edit["connection"] = Value::Null;
    assert!(command(edit).is_err());
    let entry = entry();
    assert!(Credential::decode(&json!({"base_url":entry.base_url}).to_string(), &entry).is_err());
}

#[test]
fn edits_guard_the_revision_seen_by_the_operator_and_keep_legacy_commands_valid() {
    let entry = entry();
    let public = serde_json::to_value(catalog(vec![entry.clone()])).unwrap();
    let revision = public["profiles"][0]["revision"].clone();
    assert_eq!(revision, json!(entry.revision));
    for mut edit in [
        json!({"action":"configure_endpoint","profile":"test","name":"Edited"}),
        json!({"action":"configure_model","profile":"test","model":"model","efforts":[]}),
    ] {
        assert!(command(edit.clone()).is_ok());
        edit["expected_revision"] = revision.clone();
        let expected_revision = match command(edit.clone()).unwrap() {
            CompatibleCommand::ConfigureEndpoint {
                expected_revision, ..
            }
            | CompatibleCommand::ConfigureModel {
                expected_revision, ..
            } => expected_revision,
            _ => panic!(),
        };
        assert_eq!(expected_revision, Some(entry.revision));
        assert!(Entry::for_edit(Some(&entry), expected_revision).is_ok());
        edit["expected_revision"] = Value::Null;
        assert!(command(edit.clone()).is_err());
        edit["expected_revision"] = json!("invalid");
        assert!(command(edit).is_err());
    }
    assert!(matches!(
        Entry::for_edit(Some(&entry), Some(Uuid::new_v4())),
        Err(Error::Conflict)
    ));
    assert!(matches!(
        Entry::for_edit(None, Some(entry.revision)),
        Err(Error::Conflict)
    ));
    assert!(Entry::for_edit(Some(&entry), None).is_ok());
    assert!(matches!(Entry::for_edit(None, None), Err(Error::NotFound)));
}

#[test]
fn temporary_discovery_gaps_preserve_settings_until_an_active_model_needs_space() {
    let mut entry = entry();
    entry.models.push("active".into());
    let defaults: ModelDefaults =
        serde_json::from_value(json!({"reasoning_effort":"low"})).unwrap();
    for index in 0..MAX_CONFIGURED_MODELS - 1 {
        let model = format!("absent-{index}");
        entry.efforts.insert(model.clone(), vec!["low".into()]);
        entry.model_defaults.insert(model, defaults.clone());
    }
    entry
        .configure_model("active".into(), vec!["low".into()], Some(defaults.clone()))
        .ok()
        .unwrap();
    assert_eq!(entry.model_defaults.len(), MAX_CONFIGURED_MODELS);
    assert_eq!(entry.efforts.len(), MAX_CONFIGURED_MODELS);
    entry
        .configure_model("model".into(), vec!["low".into()], Some(defaults))
        .ok()
        .unwrap();
    assert_eq!(entry.model_defaults.len(), 2);
    assert_eq!(entry.efforts.len(), 2);
    for id in ["active", "model"] {
        assert!(entry.model_defaults.contains_key(id));
        assert!(entry.efforts.contains_key(id));
    }
}
