use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::PathBuf,
    time::Duration,
};

use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    time::timeout,
};

use super::*;

struct Fixture {
    dir: tempfile::TempDir,
    owner: Uuid,
    listener: TcpListener,
    key: String,
}

fn private_file(path: &Path, content: &str) {
    fs::write(path, content).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o600)).unwrap();
}

impl Fixture {
    async fn new() -> Self {
        let fixture = Self {
            dir: tempfile::tempdir().unwrap(),
            owner: Uuid::new_v4(),
            listener: TcpListener::bind("127.0.0.1:0").await.unwrap(),
            key: Uuid::new_v4().to_string(),
        };
        let root = fixture.dir.path();
        fs::set_permissions(root, fs::Permissions::from_mode(0o700)).unwrap();
        fixture.configure(&format!(
            "http://{}/v1",
            fixture.listener.local_addr().unwrap()
        ));
        fixture
    }

    fn config(&self) -> PathBuf {
        self.dir.path().join("profiles.json")
    }

    fn configure(&self, base: &str) {
        private_file(
            &self.config(),
            &json!({
                "owner": self.owner, "profiles": [{
                    "id": "local", "base_url": base,
                    "efforts": { "org/Model-V1": ["low", "high"] }
                }]
            })
            .to_string(),
        );
    }

    fn vault(&self) -> Vault {
        Vault::Fixture(Some(json!({"base_url":format!("http://{}/v1", self.listener.local_addr().unwrap()),"api_key":self.key}).to_string()))
    }

    fn open(&self) -> Service {
        Service::open(&self.config(), self.owner, self.vault())
            .ok()
            .unwrap()
    }

    // One real HTTP exchange through the SDK. Neither the fake credential nor
    // request headers are included in assertion output.
    async fn receive_body(&self, completion: bool) -> (TcpStream, Option<Value>) {
        let (socket, _) = self.listener.accept().await.unwrap();
        let mut socket = BufReader::new(socket);
        let mut line = String::new();
        socket.read_line(&mut line).await.unwrap();
        assert_eq!(
            line,
            if completion {
                "POST /v1/chat/completions HTTP/1.1\r\n"
            } else {
                "GET /v1/models HTTP/1.1\r\n"
            }
        );
        let mut authenticated = false;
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
                    assert!(!authenticated && value == format!("Bearer {}", self.key));
                    authenticated = true;
                }
                "content-length" => length = value.parse().unwrap(),
                "openai-organization" | "openai-project" => panic!("ambient tenant header"),
                _ => (),
            }
        }
        assert!(authenticated);
        let mut body = vec![0; length];
        socket.read_exact(&mut body).await.unwrap();
        let body = (!body.is_empty()).then(|| serde_json::from_slice(&body).unwrap());
        (socket.into_inner(), body)
    }

    async fn receive(&self, expected: Option<Value>) -> TcpStream {
        let (socket, body) = self.receive_body(expected.is_some()).await;
        assert_eq!(body, expected);
        socket
    }

    async fn reply<T>(
        &self,
        expected: Option<Value>,
        response: &str,
        pending: impl Future<Output = Result<T, Error>>,
    ) -> Result<T, Error> {
        let server = async {
            let mut socket = self.receive(expected).await;
            socket.write_all(response.as_bytes()).await.unwrap();
            socket.shutdown().await.unwrap();
        };
        timeout(Duration::from_secs(3), async {
            tokio::join!(pending, server)
        })
        .await
        .unwrap()
        .0
    }

    async fn save(&self, service: &Service, name: &str) -> CompatibleCatalog {
        let command = CompatibleCommand::Save {
            profile: "local".into(),
            name: name.into(),
        };
        self.reply(
            None,
            &ok(json!({"data":[{"id":"org/Model-V1","metadata":"omit"}]})),
            service.apply(self.owner, command),
        )
        .await
        .ok()
        .unwrap()
    }
}

fn ok(body: Value) -> String {
    format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{body}")
}

fn remove() -> CompatibleCommand {
    CompatibleCommand::Remove {
        profile: "local".into(),
    }
}

fn refresh() -> CompatibleCommand {
    CompatibleCommand::Refresh {
        profile: "local".into(),
    }
}

#[tokio::test]
async fn discovery_inference_and_removal_survive_restarts_without_serializing_keys() {
    let fixture = Fixture::new().await;
    let owner = fixture.owner;
    let service = fixture.open();
    assert!(matches!(
        Service::open(&fixture.config(), owner, fixture.vault()),
        Err(Error::Conflict)
    ));
    let catalog = fixture.save(&service, "Local model").await;
    assert_eq!(catalog.endpoints[0].id, "compatible-local");
    assert_eq!(catalog.endpoints[0].models[0].efforts, ["low", "high"]);
    assert!(
        !serde_json::to_string(&catalog)
            .unwrap()
            .contains(&fixture.key)
    );
    let state = fixture.dir.path().join("endpoints.json");
    assert!(!fs::read_to_string(&state).unwrap().contains(&fixture.key));
    assert_eq!(
        fs::metadata(&state).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let renamed = fixture.save(&service, "Updated").await;
    assert_eq!(renamed.endpoints.len(), 1);
    drop(service);
    let service = fixture.open();
    assert_eq!(
        service.list(owner).ok().unwrap().unwrap().endpoints[0].name,
        "Updated"
    );
    let request = json!({
        "model":"org/Model-V1","messages":[{"role":"user","content":"Hello"}],
        "stream":false,"max_completion_tokens":2048,"reasoning_effort":"low"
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
            service.complete(
                owner,
                "compatible-local",
                "org/Model-V1",
                "Hello",
                Some("low"),
            ),
        )
        .await
        .ok()
        .unwrap();
    assert_eq!(completion.text, "Hi");
    assert_eq!(completion.input_tokens, Some(12));
    assert_eq!(completion.output_tokens, Some(9));
    assert_eq!(completion.cache_read_tokens, Some(0));
    assert_eq!(completion.reasoning_tokens, Some(8));
    let refreshed = fixture
        .reply(
            None,
            &ok(json!({"data":[{"id":"replacement"}]})),
            service.apply(owner, refresh()),
        )
        .await
        .ok()
        .unwrap();
    assert_eq!(refreshed.endpoints[0].models[0].id, "replacement");
    assert!(matches!(
        service
            .complete(owner, "compatible-local", "org/Model-V1", "Hello", None)
            .await,
        Err(Error::NotFound)
    ));
    for _ in 0..2 {
        assert!(
            service
                .apply(owner, remove())
                .await
                .ok()
                .unwrap()
                .endpoints
                .is_empty()
        );
    }
    drop(service);
    assert!(
        fixture
            .open()
            .list(owner)
            .ok()
            .unwrap()
            .unwrap()
            .endpoints
            .is_empty()
    );
}

#[tokio::test]
async fn operator_input_cannot_replace_the_host_address_or_raw_credential() {
    for command in [
        json!({"action":"save","profile":"local","name":"Hi","base_url":"https://other.invalid"}),
        json!({"action":"save","profile":"local","name":"Hi","api_key":"invalid"}),
        json!({"action":"remove","profile":"local","name":"Hi"}),
        json!({"action":"save","profile":"local"}),
    ] {
        assert!(serde_json::from_value::<CompatibleCommand>(command).is_err());
    }
    let fixture = Fixture::new().await;
    let other = Uuid::new_v4();
    assert!(Service::open(&fixture.config(), other, fixture.vault()).is_err());
    let service = fixture.open();
    assert!(matches!(service.list(other), Err(Error::Forbidden)));
    assert!(matches!(
        service.apply(other, remove()).await,
        Err(Error::Forbidden)
    ));
    assert!(matches!(
        service
            .complete(other, "compatible-local", "org/Model-V1", "Hi", None)
            .await,
        Err(Error::Forbidden)
    ));
    let unknown = CompatibleCommand::Save {
        profile: "other".into(),
        name: "Other".into(),
    };
    assert!(matches!(
        service.apply(fixture.owner, unknown).await,
        Err(Error::InvalidInput)
    ));
    fixture.save(&service, "Local").await;
    assert!(matches!(
        service
            .complete(
                fixture.owner,
                "compatible-local",
                "org/Model-V1",
                "Hi",
                Some("other")
            )
            .await,
        Err(Error::InvalidInput)
    ));
    drop(service);
    fixture.configure("https://changed.invalid/v1");
    assert!(Service::open(&fixture.config(), fixture.owner, fixture.vault()).is_err());
}

#[tokio::test]
async fn unsafe_bases_keys_and_state_fail_closed() {
    let fixture = Fixture::new().await;
    for base in [
        "http://remote.invalid/v1",
        "http://127.0.0.1/v1",
        "http://127.1:80/v1",
        "https://provider.invalid/v1?key=x",
        "https://user@provider.invalid/v1",
        "https://provider.invalid/v1/",
        "https://provider.invalid/%2f",
        "https://provider.invalid/a/../b",
        "https://provider.invalid/v1#foo",
        "http://[::1]:0/v1",
    ] {
        fixture.configure(base);
        assert!(Service::open(&fixture.config(), fixture.owner, fixture.vault()).is_err());
    }
    fixture.configure("https://provider.invalid/v1");
    assert!(Service::open(&fixture.config(), fixture.owner, fixture.vault()).is_ok());
    let config = fixture.config();
    fs::set_permissions(&config, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(Service::open(&config, fixture.owner, fixture.vault()).is_err());
    fs::remove_file(&config).unwrap();
    symlink(fixture.dir.path().join("untrusted"), &config).unwrap();
    assert!(Service::open(&config, fixture.owner, fixture.vault()).is_err());
    fs::remove_file(&config).unwrap();
    fixture.configure("https://provider.invalid/v1");
    let mut legacy: Value = serde_json::from_slice(&fs::read(&config).unwrap()).unwrap();
    legacy["profiles"][0]["api_key_file"] = json!("provider.key");
    private_file(&config, &legacy.to_string());
    assert!(Service::open(&config, fixture.owner, fixture.vault()).is_err());
    fixture.configure("https://provider.invalid/v1");
    private_file(&fixture.dir.path().join("endpoints.json"), "{}");
    assert!(Service::open(&fixture.config(), fixture.owner, fixture.vault()).is_err());
}

#[tokio::test]
async fn discovery_rejects_hostile_responses_and_keeps_the_last_success() {
    let fixture = Fixture::new().await;
    let service = fixture.open();
    fixture.save(&service, "Local").await;
    let refresh_models = || service.apply(fixture.owner, refresh());
    for response in [
        ok(json!({"data":[{"id":fixture.key}]})),
        ok(json!({"data":[{"id":"duplicate"},{"id":"duplicate"}]})),
        ok(json!({"data":[{"id":"bad id"}]})),
        ok(json!({"data":[["model"]]})),
        ok(json!({"data": (0..257).map(|i|json!({"id":i.to_string()})).collect::<Vec<_>>()})),
        format!(
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://{}/private\r\nContent-Length: 0\r\n\r\n",
            fixture.listener.local_addr().unwrap()
        ),
        "HTTP/1.1 200 OK\r\nContent-Length: 1000000000\r\n\r\n".into(),
        format!(
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n80001\r\n{}\r\n0\r\n\r\n",
            " ".repeat(512 * 1024 + 1)
        ),
    ] {
        assert!(matches!(
            fixture.reply(None, &response, refresh_models()).await,
            Err(Error::Unavailable)
        ));
    }
    let throttled = "HTTP/1.1 429 Too Many Requests\r\nContent-Length: 0\r\n\r\n";
    assert!(matches!(
        fixture.reply(None, throttled, refresh_models()).await,
        Err(Error::Throttled)
    ));
    let catalog = service.list(fixture.owner).ok().unwrap().unwrap();
    assert_eq!(catalog.endpoints[0].models[0].id, "org/Model-V1");
}

#[tokio::test]
async fn stale_refresh_cannot_restore_an_endpoint_after_removal() {
    let fixture = Fixture::new().await;
    let service = fixture.open();
    fixture.save(&service, "Local").await;
    let server = async {
        let mut socket = fixture.receive(None).await;
        assert!(service.apply(fixture.owner, remove()).await.is_ok());
        socket
            .write_all(ok(json!({"data":[{"id":"stale"}]})).as_bytes())
            .await
            .unwrap();
    };
    let (result, ()) = timeout(Duration::from_secs(3), async {
        tokio::join!(service.apply(fixture.owner, refresh()), server)
    })
    .await
    .unwrap();
    assert!(matches!(result, Err(Error::Conflict)));
    drop(service);
    assert!(
        fixture
            .open()
            .list(fixture.owner)
            .ok()
            .unwrap()
            .unwrap()
            .endpoints
            .is_empty()
    );
}

#[tokio::test]
async fn inference_rejects_bad_results_without_inventing_usage() {
    let fixture = Fixture::new().await;
    let service = fixture.open();
    fixture.save(&service, "Local").await;
    let send = async |reply: Value| {
        let request = json!({
            "model":"org/Model-V1","messages":[{"role":"user","content":"Hi"}],
            "stream":false,"max_completion_tokens":2048
        });
        fixture
            .reply(
                Some(request),
                &ok(reply),
                service.complete(
                    fixture.owner,
                    "compatible-local",
                    "org/Model-V1",
                    "Hi",
                    None,
                ),
            )
            .await
    };
    let choices = json!([{"message":{"content":"Hello"}}]);
    let valid = send(json!({"choices":choices})).await.ok().unwrap();
    assert_eq!(valid.input_tokens, None);
    assert_eq!(valid.output_tokens, None);
    assert_eq!(valid.cache_read_tokens, None);
    assert_eq!(valid.reasoning_tokens, None);
    for reply in [
        json!({"choices":[]}),
        json!({"choices":[{"message":{"content":" "}}]}),
        json!({"choices":[{"message":{"content":fixture.key}}]}),
        json!({"choices":[{"message":{"content":"a".repeat(16385)}}]}),
        json!({"choices":[{"message":{"content":"unfinished"},"finish_reason":"length"}]}),
        json!({"choices":choices,"usage":{"prompt_tokens":9007199254740992_u64}}),
        json!({"choices":choices,"usage":{"prompt_tokens":1,"prompt_tokens_details":{"cached_tokens":2}}}),
        json!({"choices":choices,"usage":{"completion_tokens":2,"completion_tokens_details":{"reasoning_tokens":3}}}),
    ] {
        assert!(matches!(send(reply).await, Err(Error::Unavailable)));
    }
}

#[tokio::test]
async fn operator_chat_sends_only_one_prompt_and_rejects_escaped_key_echoes() {
    let fixture = Fixture::new().await;
    let service = fixture.open();
    fixture.save(&service, "Private endpoint name").await;
    let transcript = json!({
        "message":"What else?", "history":[{"user":"Hi","assistant":"Hello"}]
    });
    let escaped = format!(
        r#"{{"text":"echo {}","action":"none"}}"#,
        fixture.key.replace('-', r"\u002d")
    );
    for (content, expected) in [
        ("Hello!", Some(json!({"text":"Hello!","tool":"reply"}))),
        (
            r#"{"text":"Here you go","action":"options_models"}"#,
            Some(json!({"text":"Here you go","intent":"options_models","tool":"options"})),
        ),
        (escaped.as_str(), None),
    ] {
        let id = Uuid::new_v4();
        let command: crate::chat::ChatCommand = serde_json::from_value(json!({
            "request_id":id, "provider":"compatible-local", "model":"org/Model-V1",
            "message":transcript["message"], "history":transcript["history"],
        }))
        .unwrap();
        assert!(matches!(command.compatible_model(), Ok(true)));
        let server = async {
            let (mut socket, body) = fixture.receive_body(true).await;
            let body = body.unwrap();
            let prompt = body["messages"][0]["content"].as_str().unwrap();
            for private in [
                &fixture.key,
                &id.to_string(),
                &fixture.owner.to_string(),
                "Private endpoint name",
                "compatible-local",
                "org/Model-V1",
            ] {
                assert!(!prompt.contains(private));
            }
            assert_eq!(
                body,
                json!({
                    "model":"org/Model-V1", "stream":false, "max_completion_tokens":2048,
                    "messages":[{"role":"user","content":prompt}]
                })
            );
            let (_, conversation) = prompt.rsplit_once('\n').unwrap();
            assert_eq!(
                serde_json::from_str::<Value>(conversation).unwrap(),
                transcript
            );
            let reply = ok(json!({"choices":[{"message":{"content":content}}]}));
            socket.write_all(reply.as_bytes()).await.unwrap();
            socket.shutdown().await.unwrap();
        };
        let (result, ()) = timeout(Duration::from_secs(3), async {
            tokio::join!(command.compatible_reply(&service, fixture.owner), server)
        })
        .await
        .unwrap();
        if let Some(expected) = expected {
            assert_eq!(
                serde_json::to_value(result.ok().unwrap()).unwrap(),
                expected
            );
        } else {
            assert!(matches!(result, Err(Error::Unavailable)));
        }
    }
}

#[tokio::test]
async fn chat_rejects_replay_and_bounds_turns_across_all_profiles() {
    let fixture = Fixture::new().await;
    let service = fixture.open();
    let turn = Uuid::new_v4();
    assert!(matches!(
        service.begin_chat(Uuid::new_v4(), turn),
        Err(Error::Forbidden)
    ));
    let guard = service.begin_chat(fixture.owner, turn).ok().unwrap();
    assert!(matches!(
        service.begin_chat(fixture.owner, Uuid::new_v4()),
        Err(Error::Throttled)
    ));
    drop(guard);
    assert!(matches!(
        service.begin_chat(fixture.owner, turn),
        Err(Error::Conflict)
    ));
    for _ in 1..12 {
        assert!(service.begin_chat(fixture.owner, Uuid::new_v4()).is_ok());
    }
    assert!(matches!(
        service.begin_chat(fixture.owner, Uuid::new_v4()),
        Err(Error::Throttled)
    ));
}

#[tokio::test]
async fn missing_invalid_and_rebound_vault_keys_stop_before_discovery() {
    let fixture = Fixture::new().await;
    for value in [
        None,Some("invalid".to_owned()),
        Some(json!({"base_url":"https://other.invalid/v1","api_key":"fixture"}).to_string()),
        Some(json!({"base_url":format!("http://{}/v1",fixture.listener.local_addr().unwrap()),"api_key":"line\nbreak"}).to_string())
    ] {
        let service=Service::open(&fixture.config(),fixture.owner,Vault::Fixture(value)).ok().unwrap();
        let command=CompatibleCommand::Save{profile:"local".into(),name:"Test".into()};
        assert!(matches!(service.apply(fixture.owner,command).await,Err(Error::Unavailable)));
        assert!(!fixture.dir.path().join("endpoints.json").exists());
    }
}
