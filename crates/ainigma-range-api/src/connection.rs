//! Only the local catalog owner can send commands to the host supervisor.
//! The import command carries pasted auth material over the owner-only socket.
//! Never log, persist or expose that command body in API responses.
use std::{
    env, io,
    os::unix::fs::{FileTypeExt, MetadataExt},
    path::{Path, PathBuf},
    time::Duration,
};

use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::UnixStream,
    time::timeout,
};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::error::Error;

const LOCAL_ORIGIN: &str = "http://localhost:55410";
const MAX_REPLY: u64 = 256;
const MAX_COMMAND: usize = 17 * 1024;

#[derive(Clone, Default)]
pub struct Access {
    pub(crate) owner: Option<Uuid>,
    socket: Option<PathBuf>,
}

impl Access {
    pub fn from_env() -> Result<Self, &'static str> {
        let owner = env::var_os("RANGE_CATALOG_OWNER")
            .map(|value| {
                value
                    .to_str()
                    .and_then(|id| Uuid::try_parse(id).ok())
                    .ok_or("invalid RANGE_CATALOG_OWNER")
            })
            .transpose()?;
        let socket = env::var_os("RANGE_CATALOG_SOCKET").map(PathBuf::from);
        if socket
            .as_ref()
            .is_some_and(|path| !path.is_absolute() || owner.is_none())
        {
            return Err("RANGE_CATALOG_SOCKET requires an absolute path and RANGE_CATALOG_OWNER");
        }
        Ok(Self { owner, socket })
    }

    /// A personal snapshot stays private even when management is disabled.
    pub fn authorize(&self, user: Uuid, origin: &str) -> Result<Option<&Path>, Error> {
        match self.owner {
            Some(owner) if owner != user => Err(Error::Forbidden),
            Some(_) if origin == LOCAL_ORIGIN => Ok(self.socket.as_deref()),
            _ => Ok(None),
        }
    }
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexAuth {
    #[schema(pattern = "^chatgpt$")]
    auth_mode: String,
    #[serde(rename = "OPENAI_API_KEY", deserialize_with = "Option::deserialize")]
    #[schema(required = true, nullable = true)]
    openai_api_key: Option<String>,
    tokens: CodexTokens,
    last_refresh: String,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexTokens {
    id_token: String,
    access_token: String,
    refresh_token: String,
    oauth_provenance: CodexOAuthProvenance,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    login_owner_id: Option<String>,
    account_id: String,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexOAuthProvenance {
    issuer: String,
    client_id: String,
}

#[derive(Clone, Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum ConnectionCommand {
    Connect {},
    Refresh {},
    Disconnect {},
    Import { auth: Box<CodexAuth> },
}

#[derive(Clone, Copy)]
enum ConnectionKind {
    Connect,
    Refresh,
    Disconnect,
    Import,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ConnectionResult {
    #[schema(
        required = true,
        pattern = "^http://127[.]0[.]0[.]1:[1-9][0-9]{0,4}/connect/[a-f0-9]{64}$"
    )]
    continue_url: Option<String>,
    revocation_unconfirmed: bool,
}

fn continuation(url: &str) -> bool {
    let Some((port, token)) = url
        .strip_prefix("http://127.0.0.1:")
        .and_then(|tail| tail.split_once("/connect/"))
    else {
        return false;
    };
    port.parse::<u16>()
        .is_ok_and(|n| n != 0 && n.to_string() == port)
        && ainigma_range_api::hex_digest(token)
}

async fn private_socket(path: &Path) -> io::Result<UnixStream> {
    let metadata = tokio::fs::symlink_metadata(path).await?;
    let uid = rustix::process::geteuid().as_raw();
    if !metadata.file_type().is_socket() || metadata.mode() & 0o077 != 0 || metadata.uid() != uid {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let stream = UnixStream::connect(path).await?;
    if stream.peer_cred()?.uid() != uid {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    Ok(stream)
}

pub async fn exchange(socket: &Path, line: &str, max_reply: u64) -> Result<String, Error> {
    let mut reply = String::new();
    timeout(Duration::from_secs(13), async {
        let mut stream = private_socket(socket).await?;
        stream.write_all(line.as_bytes()).await?;
        stream.take(max_reply + 1).read_to_string(&mut reply).await
    })
    .await
    .map_err(|_| Error::Unavailable)?
    .map_err(|_| Error::Unavailable)?;
    if reply.len() as u64 > max_reply || reply.pop() != Some('\n') || reply.contains(['\n', '\r']) {
        return Err(Error::Unavailable);
    }
    Ok(reply)
}

impl ConnectionCommand {
    pub async fn execute(self, socket: &Path) -> Result<ConnectionResult, Error> {
        let (command, kind) = match self {
            Self::Connect {} => ("connect\n".to_string(), ConnectionKind::Connect),
            Self::Refresh {} => ("refresh\n".to_string(), ConnectionKind::Refresh),
            Self::Disconnect {} => ("disconnect\n".to_string(), ConnectionKind::Disconnect),
            Self::Import { auth } => {
                let auth = serde_json::to_string(&auth).map_err(|_| Error::InvalidInput)?;
                let command = format!("import {auth}\n");
                if command.len() > MAX_COMMAND {
                    return Err(Error::InvalidInput);
                }
                (command, ConnectionKind::Import)
            }
        };
        let line = exchange(socket, &command, MAX_REPLY).await?;
        let (continue_url, revocation_unconfirmed) = match (kind, line.as_str()) {
            (ConnectionKind::Connect, url) if continuation(url) => (Some(url.to_owned()), false),
            (ConnectionKind::Refresh | ConnectionKind::Disconnect, "ok") => (None, false),
            (ConnectionKind::Import, "ok") => (None, false),
            (ConnectionKind::Import, "invalid") => return Err(Error::InvalidInput),
            (ConnectionKind::Disconnect, "unconfirmed") => (None, true),
            _ => return Err(Error::Unavailable),
        };
        Ok(ConnectionResult {
            continue_url,
            revocation_unconfirmed,
        })
    }
}

#[cfg(test)]
mod tests {
    use std::{fs, os::unix::fs::PermissionsExt};

    use serde_json::json;
    use tokio::{
        io::{AsyncBufReadExt, BufReader},
        net::UnixListener,
    };

    use super::*;
    use crate::{chat::ChatCommand, routes};

    #[test]
    fn only_the_owner_at_the_local_origin_can_manage_a_private_catalog() {
        let owner = Uuid::new_v4();
        let mut access = Access::default();
        assert!(matches!(access.authorize(owner, LOCAL_ORIGIN), Ok(None)));
        access.owner = Some(owner);
        assert!(matches!(access.authorize(owner, LOCAL_ORIGIN), Ok(None)));
        access.socket = Some("/private/manager.sock".into());
        assert!(matches!(access.authorize(owner, LOCAL_ORIGIN), Ok(Some(_))));
        for origin in [
            LOCAL_ORIGIN,
            "http://localhost:55400",
            "https://example.test",
        ] {
            assert!(matches!(
                access.authorize(Uuid::new_v4(), origin),
                Err(Error::Forbidden)
            ));
        }
        assert!(matches!(
            access.authorize(owner, "http://localhost:55400"),
            Ok(None)
        ));
    }

    #[test]
    fn continuation_url_is_a_canonical_ipv4_loopback_capability() {
        let token = "a".repeat(64);
        assert!(continuation(&format!(
            "http://127.0.0.1:65535/connect/{token}"
        )));
        for invalid in [
            format!("http://127.0.0.1:65536/connect/{token}"),
            format!("http://127.0.0.1:0/connect/{token}"),
            format!("http://127.0.0.1:01/connect/{token}"),
            format!("http://localhost:8080/connect/{token}"),
            format!("http://127.0.0.1:8080@other.test/connect/{token}"),
            format!("http://127.0.0.1:8080/connect/{token}?next=other"),
            format!("http://127.0.0.1:8080/connect/{}", token.to_uppercase()),
            format!("http://127.0.0.1:8080/connect/{token}\r"),
        ] {
            assert!(!continuation(&invalid));
        }
    }

    async fn supervise<T>(
        listener: &UnixListener,
        expected: &str,
        reply: &str,
        pending: impl Future<Output = Result<T, Error>>,
    ) -> Result<T, Error> {
        let supervisor = async {
            let (stream, _) = listener.accept().await.unwrap();
            let mut stream = BufReader::new(stream);
            let mut line = String::new();
            stream.read_line(&mut line).await.unwrap();
            assert_eq!(line, format!("{expected}\n"));
            stream.write_all(reply.as_bytes()).await.unwrap();
        };
        let (result, ()) = timeout(Duration::from_secs(2), async {
            tokio::join!(pending, supervisor)
        })
        .await
        .unwrap();
        result
    }

    #[tokio::test]
    async fn private_socket_accepts_only_bounded_action_specific_replies() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("manager.sock");
        let listener = UnixListener::bind(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o666)).unwrap();
        assert!(matches!(
            ConnectionCommand::Refresh {}.execute(&path).await,
            Err(Error::Unavailable)
        ));
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        let url = format!("http://127.0.0.1:8080/connect/{}", "a".repeat(64));
        let ok = json!({"continue_url":null,"revocation_unconfirmed":false});
        for (action, reply, expected) in [
            (
                "connect",
                format!("{url}\n"),
                Some(json!({"continue_url":url,"revocation_unconfirmed":false})),
            ),
            ("refresh", "ok\n".into(), Some(ok.clone())),
            ("disconnect", "ok\n".into(), Some(ok)),
            (
                "disconnect",
                "unconfirmed\n".into(),
                Some(json!({"continue_url":null,"revocation_unconfirmed":true})),
            ),
            ("refresh", "unconfirmed\n".into(), None),
            ("refresh", format!("{url}\n"), None),
            ("connect", "ok\n".into(), None),
            ("disconnect", "error\n".into(), None),
            ("refresh", "ok\nok\n".into(), None),
            ("refresh", "ok".into(), None),
            ("refresh", "sensitive".repeat(32), None),
        ] {
            let command: ConnectionCommand =
                serde_json::from_value(json!({"action":action})).unwrap();
            let result = supervise(&listener, action, &reply, command.execute(&path)).await;
            match expected {
                Some(body) => assert_eq!(serde_json::to_value(result.ok().unwrap()).unwrap(), body),
                None => assert!(matches!(result, Err(Error::Unavailable))),
            }
        }
        let auth: CodexAuth = serde_json::from_value(json!({
            "auth_mode": "chatgpt",
            "OPENAI_API_KEY": null,
            "tokens": {
                "id_token": "one.two.three",
                "access_token": "four.five.six",
                "refresh_token": "refresh",
                "oauth_provenance": {
                    "issuer": "https://auth.openai.com",
                    "client_id": "oaiapp_fixture"
                },
                "login_owner_id": "login",
                "account_id": "account"
            },
            "last_refresh": "2026-12-15T12:34:56Z"
        }))
        .unwrap();
        let expected = format!("import {}", serde_json::to_string(&auth).unwrap());
        let import = ConnectionCommand::Import {
            auth: Box::new(auth),
        };
        assert!(
            supervise(&listener, &expected, "ok\n", import.clone().execute(&path))
                .await
                .is_ok()
        );
        assert!(matches!(
            supervise(&listener, &expected, "invalid\n", import.execute(&path)).await,
            Err(Error::InvalidInput)
        ));
    }

    #[tokio::test]
    async fn chat_sends_only_the_documented_command_and_requires_one_matching_reply() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("manager.sock");
        let listener = UnixListener::bind(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        let send = async |intent: &str, reply: &str| {
            let id = Uuid::new_v4();
            let command: ChatCommand = serde_json::from_value(json!({
                "request_id": id, "provider": "p-1", "model": "m_1.2", "intent": intent
            }))
            .unwrap();
            let line = format!(
                r#"{{"request_id":"{id}","provider":"p-1","model":"m_1.2","intent":"{intent}"}}"#
            );
            supervise(&listener, &line, reply, command.execute(&path)).await
        };
        let spec = serde_json::to_value(routes::api().1).unwrap();
        let intents = &spec["components"]["schemas"]["ChatIntent"]["enum"];
        for intent in intents.as_array().unwrap() {
            let intent = intent.as_str().unwrap();
            let (tool, _) = intent.split_once('_').unwrap();
            let body = json!({"tool":tool,"text":"界".repeat(1800)});
            let result = send(intent, &format!("{body}\n")).await.ok().unwrap();
            assert_eq!(serde_json::to_value(result).unwrap(), body);
        }
        let views = &spec["components"]["schemas"]["ChatView"]["enum"];
        for view in views.as_array().unwrap() {
            let id = Uuid::new_v4();
            let command: ChatCommand = serde_json::from_value(json!({
                "request_id": id, "provider": "p", "model": "m", "intent": "help_models", "view": view
            }))
            .unwrap();
            let line = format!(
                r#"{{"request_id":"{id}","provider":"p","model":"m","intent":"help_models","view":{view}}}"#
            );
            let reply = "{\"text\":\"help\",\"tool\":\"help\"}\n";
            assert!(
                supervise(&listener, &line, reply, command.execute(&path))
                    .await
                    .is_ok()
            );
        }
        assert!(matches!(
            send("help_models", "limited\n").await,
            Err(Error::Throttled)
        ));
        let valid = json!({"text":"help","tool":"help"});
        for reply in [
            "error\n".into(),
            "limited\nlimited\n".into(),
            valid.to_string(),
            format!("{valid}\r\n"),
            format!("{valid}\n\n"),
            format!("{valid}{}\n", " ".repeat(24 * 1024)),
            "[\"help\",\"help\"]\n".into(),
            "{\"text\":\"help\",\"tool\":\"help\",\"tool\":\"help\"}\n".into(),
            format!("{}\n", json!({"tool":"help","text":""})),
            format!("{}\n", json!({"tool":"help","text":"ok","extra":true})),
            format!("{}\n", json!({"tool":{"help":null},"text":"ok"})),
            format!("{}\n", json!({"tool":"navigate","text":"ok"})),
            format!("{}\n", json!({"tool":"help","text":" \t"})),
            format!("{}\n", json!({"tool":"help","text":"界".repeat(1801)})),
        ] {
            assert!(matches!(
                send("help_models", &reply).await,
                Err(Error::Unavailable)
            ));
        }
    }
}
