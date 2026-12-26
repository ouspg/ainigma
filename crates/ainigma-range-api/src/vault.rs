//! Only the trusted host uses these calls. Neither secret values nor their
//! Vault identifiers are part of the HTTP API or of the model catalog.
use std::io::{self, Read, Write};
use std::os::fd::AsFd;
use std::time::Duration;

use rustix::fs::{FileType, fstat};
use secrecy::ExposeSecret;
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{PgPool, Postgres, pool::PoolConnection};
use tokio::time::timeout;
use uuid::Uuid;

use crate::{
    auth, compatible, connection,
    error::Error,
    model::JsonObject,
    plan,
    subscription::{self, AccessError, MAX_PROFILE, PROVIDER as CHATGPT, Subscription},
    tool_calling::{InferenceMessage, InferenceTool, MAX_PLAN_FRAME_BYTES as MAX_FRAME},
};

pub enum Vault {
    Database(PgPool),
    #[cfg(test)]
    Fixture(Option<String>),
}

// Check the actual session before sending either secret. A check inside
// the function would be too late for bind logs. Require the same protection
// before reading a refresh token that might be spent by the next request.
pub(crate) async fn private_connection(db: &PgPool) -> Result<PoolConnection<Postgres>, Error> {
    let mut conn = db.acquire().await.map_err(|_| Error::Unavailable)?;
    let private = sqlx::query_scalar::<_, bool>(
        "select current_setting('log_parameter_max_length') = '0'
         and current_setting('log_parameter_max_length_on_error') = '0'",
    )
    .fetch_one(&mut *conn)
    .await
    .map_err(|_| Error::Unavailable)?;
    if !private {
        return Err(Error::Unavailable);
    }
    Ok(conn)
}

impl Vault {
    pub async fn read(&self, owner: Uuid, provider: &str) -> Result<Option<String>, Error> {
        match self {
            Self::Database(db) => timeout(Duration::from_secs(4), async {
                let mut conn = private_connection(db).await?;
                sqlx::query_scalar("select private.range_provider_read($1,$2)")
                    .bind(owner)
                    .bind(provider)
                    .fetch_one(&mut *conn)
                    .await
                    .map_err(|_| Error::Unavailable)
            })
            .await
            .map_err(|_| Error::Unavailable)?,
            #[cfg(test)]
            Self::Fixture(value) => Ok(value.clone()),
        }
    }

    pub async fn write(
        &self,
        owner: Uuid,
        provider: &str,
        value: &str,
        expected: Option<&str>,
    ) -> Result<bool, Error> {
        match self {
            Self::Database(db) => timeout(Duration::from_secs(4), async {
                let mut conn = private_connection(db).await?;
                sqlx::query_scalar("select private.range_provider_write($1,$2,$3,$4)")
                    .bind(owner)
                    .bind(provider)
                    .bind(value)
                    .bind(expected)
                    .fetch_one(&mut *conn)
                    .await
                    .map_err(|_| Error::Unavailable)
            })
            .await
            .map_err(|_| Error::Unavailable)?,
            #[cfg(test)]
            Self::Fixture(_) => Err(Error::Forbidden),
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Complete {
        model: String,
        #[serde(default, deserialize_with = "crate::model::present")]
        effort: Option<String>,
        prompt: String,
        #[serde(default, deserialize_with = "crate::model::present")]
        schema: Option<Value>,
    },
    Chat {
        model: String,
        #[serde(default, deserialize_with = "crate::model::present")]
        effort: Option<String>,
        #[serde(deserialize_with = "crate::model::objects")]
        messages: Vec<InferenceMessage>,
        #[serde(deserialize_with = "crate::model::objects")]
        tools: Vec<InferenceTool>,
    },
    PrepareCodex {
        model: String,
        #[serde(default, deserialize_with = "crate::model::present")]
        effort: Option<String>,
    },
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Authorization {
    Trial { key: String, run_id: Uuid },
    Operator { access_token: String },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PlanCommand {
    authorization: JsonObject<Authorization>,
    request: JsonObject<Request>,
}

impl Request {
    fn selection(&self) -> (&str, Option<&str>) {
        match self {
            Self::Complete { model, effort, .. }
            | Self::Chat { model, effort, .. }
            | Self::PrepareCodex { model, effort } => (model, effort.as_deref()),
        }
    }
}

impl Authorization {
    async fn owner(self, db: &PgPool, request: &Request) -> Result<Uuid, &'static str> {
        const DENIED: &str = "plan authorization failed";
        match self {
            Self::Trial { key, run_id } => {
                if !key
                    .strip_prefix("ra_")
                    .is_some_and(ainigma_range_api::hex_digest)
                {
                    return Err(DENIED);
                }
                let (model, effort) = request.selection();
                timeout(Duration::from_secs(5), async {
                    let mut conn = private_connection(db).await.map_err(|_| DENIED)?;
                    sqlx::query_scalar("select private.range_evaluation_plan_owner($1,$2,$3,$4)")
                        .bind(key)
                        .bind(run_id)
                        .bind(model)
                        .bind(effort)
                        .fetch_one(&mut *conn)
                        .await
                        .map_err(|_| DENIED)
                })
                .await
                .map_err(|_| DENIED)?
            }
            Self::Operator { access_token } => {
                let auth = auth::Supabase::new(
                    crate::origin("RANGE_SUPABASE_URL", "http://127.0.0.1:55321")?,
                    &std::env::var("RANGE_PUBLISHABLE_KEY").map_err(|_| DENIED)?,
                )?;
                let verified = auth.validate(&access_token).await.map_err(|_| DENIED)?;
                crate::routes::revalidate(db, &verified.session_id.to_string(), verified.user_id)
                    .await
                    .map_err(|_| DENIED)?;
                Ok(verified.user_id)
            }
        }
    }
}

// Only the trusted harness parent can use the database login. The participant
// has no pipe to this command and cannot select a model or read a credential.
async fn execute(subscription: &Subscription, request: Request) -> Result<Value, plan::Error> {
    // Never interrupt a rotating refresh between exchange and Vault commit.
    // Once the grant is durable, cancellation takes precedence over inference.
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .map_err(|_| plan::Error::InferenceFailed)?;
    let grant = subscription.access().await.map_err(|error| match error {
        AccessError::ConsentRequired | AccessError::SignInRequired => plan::Error::Unauthorized,
        AccessError::Limited => plan::Error::Throttled,
        AccessError::Unavailable => plan::Error::InferenceFailed,
    })?;
    tokio::select! {
        biased;
        _=term.recv()=> Err(plan::Error::InferenceFailed),
        result=run(grant,request)=>result,
    }
}

async fn run(grant: subscription::Access, request: Request) -> Result<Value, plan::Error> {
    match request {
        Request::Complete {
            model,
            effort,
            prompt,
            schema,
        } => {
            let result =
                plan::complete(&grant, &model, effort.as_deref(), &prompt, schema.as_ref()).await?;
            Ok(plan_reply(result))
        }
        Request::Chat {
            model,
            effort,
            messages,
            tools,
        } => {
            let result =
                plan::complete_chat(&grant, &model, effort.as_deref(), &messages, &tools).await?;
            Ok(chat_reply(result))
        }
        Request::PrepareCodex { model, effort } => {
            plan::validate_selection(&plan::models(&grant).await?, &model, effort.as_deref())?;
            let mut auth = json!({"access_token":grant.token().expose_secret()});
            if let Some(id) = grant.account_id() {
                auth["account_id"] = json!(id);
            }
            Ok(auth)
        }
    }
}

fn plan_reply(completion: compatible::Completion) -> Value {
    let usage = [
        ("input_tokens", completion.input_tokens),
        ("output_tokens", completion.output_tokens),
        ("cache_read_tokens", completion.cache_read_tokens),
        ("cache_write_tokens", completion.cache_write_tokens),
        ("reasoning_tokens", completion.reasoning_tokens),
        ("tool_calls", Some(0)),
    ]
    .into_iter()
    .filter_map(|(name, count)| count.map(|n| (name.to_owned(), Value::from(n))))
    .collect::<serde_json::Map<_, _>>();
    json!({"text":completion.text,"usage":usage})
}

fn chat_reply(completion: compatible::Completion) -> Value {
    let calls = completion.tool_calls.unwrap_or_default();
    let usage = [
        ("input_tokens", completion.input_tokens),
        ("output_tokens", completion.output_tokens),
        ("cache_read_tokens", completion.cache_read_tokens),
        ("cache_write_tokens", completion.cache_write_tokens),
        ("reasoning_tokens", completion.reasoning_tokens),
        ("tool_calls", Some(calls.len() as u64)),
    ]
    .into_iter()
    .filter_map(|(name, count)| count.map(|n| (name.to_owned(), Value::from(n))))
    .collect::<serde_json::Map<_, _>>();
    let mut reply = json!({"text":completion.text,"usage":usage});
    if let Some(thinking) = completion.thinking {
        reply["thinking"] = json!(thinking);
    }
    if let Some(reasoning_items) = completion.reasoning_items
        && !reasoning_items.is_empty()
    {
        reply["reasoning_items"] = json!(reasoning_items);
    }
    if !calls.is_empty() {
        reply["tool_calls"] = json!(calls);
    }
    reply
}

async fn exchange(input: &[u8]) -> Result<Vec<u8>, &'static str> {
    let JsonObject(command): JsonObject<PlanCommand> =
        serde_json::from_slice(input).map_err(|_| "invalid plan command")?;
    let PlanCommand {
        authorization: JsonObject(authorization),
        request: JsonObject(request),
    } = command;
    let db = ainigma_range_api::database().await?;
    let owner = authorization.owner(&db, &request).await?;
    let subscription = Subscription::new(db, owner, connection::LOCAL_ORIGIN.into(), None)?;
    let reply = match execute(&subscription, request).await {
        Ok(value) => value,
        Err(error) => json!({"error":match error{
            plan::Error::Unauthorized=>"sign_in_required",
            plan::Error::Throttled=>"limited",
            plan::Error::InvalidInput=>"invalid_selection",
            plan::Error::Unavailable=>"unavailable",
            plan::Error::InferenceFailed=>"inference_failed",
        }}),
    };
    serde_json::to_vec(&reply)
        .ok()
        .filter(|out| out.len() <= MAX_FRAME)
        .ok_or("invalid plan reply")
}

// This one-time migration is exclusively for the previous Ainigma installation
// file. It is never consulted while serving HTTP or running an evaluation.
async fn migrate(vault: &Vault, owner: Uuid) -> Result<(), Error> {
    use rustix::fs::{AtFlags, fstat, statat, unlinkat};
    let invalid = |_| Error::Unavailable;
    let path = std::env::home_dir()
        .ok_or(Error::Unavailable)?
        .join(".local/state/ainigma/chatgpt");
    let dir = crate::files::directory(&path).map_err(invalid)?;
    let uid = rustix::process::geteuid().as_raw();
    let meta = fstat(&dir).map_err(|_| Error::Unavailable)?;
    if meta.st_uid != uid || meta.st_mode & 0o077 != 0 {
        return Err(Error::Forbidden);
    }
    let file = "connection.json";
    let stat = || statat(&dir, file, AtFlags::SYMLINK_NOFOLLOW).map_err(|_| Error::Unavailable);
    let before = stat()?;
    if before.st_uid != uid
        || before.st_mode & 0o077 != 0
        || before.st_nlink != 1
        || FileType::from_raw_mode(before.st_mode) != FileType::RegularFile
    {
        return Err(Error::Forbidden);
    }
    let bytes = crate::files::read(&dir, file, &mut (MAX_PROFILE as u64)).map_err(invalid)?;
    let raw = str::from_utf8(&bytes).map_err(|_| Error::InvalidInput)?;
    if !subscription::valid_profile(raw) {
        return Err(Error::InvalidInput);
    }
    let verify = || {
        let now = stat()?;
        if (now.st_dev, now.st_ino, now.st_ctime, now.st_ctime_nsec)
            != (
                before.st_dev,
                before.st_ino,
                before.st_ctime,
                before.st_ctime_nsec,
            )
        {
            return Err(Error::Conflict);
        }
        Ok(())
    };
    verify()?;
    if vault.read(owner, CHATGPT).await?.is_none()
        && !vault.write(owner, CHATGPT, raw, None).await?
    {
        return Err(Error::Conflict);
    }
    if vault.read(owner, CHATGPT).await?.as_deref() != Some(raw) {
        return Err(Error::Conflict);
    }
    verify()?;
    unlinkat(&dir, file, AtFlags::empty()).map_err(|_| Error::Unavailable)
}

// Node uses socket pairs for child-process pipes on Unix. Reject terminals,
// regular files and other output destinations for the subscription protocol.
fn pipe(fd: impl AsFd) -> bool {
    fstat(fd).is_ok_and(|s| {
        matches!(
            FileType::from_raw_mode(s.st_mode),
            FileType::Fifo | FileType::Socket
        )
    })
}

fn read_input(limit: usize) -> Result<Vec<u8>, &'static str> {
    let mut bytes = Vec::new();
    io::stdin()
        .lock()
        .take((limit + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| "cannot read input")?;
    if bytes.is_empty() || bytes.len() > limit {
        return Err("invalid credential input");
    }
    Ok(bytes)
}

pub async fn command(args: &[String]) -> Result<(), &'static str> {
    match args {
        [cmd] if cmd == "migrate-chatgpt" => {
            let owner = std::env::var("RANGE_CHATGPT_MIGRATE_OWNER")
                .ok()
                .and_then(|value| crate::routes::canonical_uuid(&value).ok())
                .filter(|id| !id.is_nil())
                .ok_or("RANGE_CHATGPT_MIGRATE_OWNER must identify the intended operator")?;
            let vault = Vault::Database(ainigma_range_api::database().await?);
            migrate(&vault, owner)
                .await
                .map_err(|_| "Ainigma installation migration failed")
        }
        [cmd] if cmd == "plan" => {
            if !pipe(io::stdin()) || !pipe(io::stdout()) {
                return Err("private subscription pipes required");
            }
            let input = read_input(MAX_FRAME)?;
            let output = exchange(&input).await?;
            io::stdout()
                .lock()
                .write_all(&output)
                .map_err(|_| "subscription reply failed")
        }
        _ => Err("invalid vault command"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn plan_usage_preserves_writes_and_does_not_zero_fill_unknowns() {
        let reply = plan_reply(compatible::Completion {
            text: "answer".into(),
            thinking: None,
            reasoning_items: None,
            input_tokens: Some(20),
            output_tokens: None,
            reasoning_tokens: None,
            cache_read_tokens: Some(0),
            cache_write_tokens: Some(3),
            tool_calls: None,
        });
        assert_eq!(
            reply,
            json!({"text":"answer","usage":{"input_tokens":20,"cache_read_tokens":0,"cache_write_tokens":3,"tool_calls":0}})
        );
    }

    #[test]
    fn chat_reply_preserves_tool_calls_and_counts_them() {
        let reply = chat_reply(compatible::Completion {
            text: "Checking".into(),
            thinking: Some("Considering".into()),
            reasoning_items: Some(vec![crate::tool_calling::InferenceReasoningItem {
                id: Some("rs_1".into()),
                encrypted_content: "enc_payload".into(),
            }]),
            input_tokens: Some(20),
            output_tokens: Some(4),
            reasoning_tokens: Some(1),
            cache_read_tokens: Some(5),
            cache_write_tokens: None,
            tool_calls: Some(vec![crate::tool_calling::InferenceToolCall {
                id: "call_1".into(),
                name: "http".into(),
                arguments: json!({"method":"GET","path":"/"}),
            }]),
        });
        assert_eq!(
            reply,
            json!({
                "text":"Checking",
                "thinking":"Considering",
                "reasoning_items":[{"id":"rs_1","encrypted_content":"enc_payload"}],
                "tool_calls":[{
                    "id":"call_1","name":"http","arguments":{"method":"GET","path":"/"}
                }],
                "usage":{
                    "input_tokens":20,"output_tokens":4,"cache_read_tokens":5,
                    "reasoning_tokens":1,"tool_calls":1
                }
            })
        );
    }
    #[test]
    fn private_protocol_has_no_general_vault_commands_or_endpoint_overrides() {
        for request in [
            r#"{"action":"read"}"#,
            r#"{"action":"write","profile":"{}","expected":null}"#,
            r#"{"action":"complete","owner":"other","model":"test","prompt":"ok"}"#,
            r#"{"action":"complete","model":"test","prompt":"ok","effort":null}"#,
            r#"{"action":"prepare_codex","model":"test","base_url":"https://example.test"}"#,
            r#"["prepare_codex","test"]"#,
        ] {
            assert!(serde_json::from_str::<JsonObject<Request>>(request).is_err());
        }
        let mut command = json!({
            "authorization":{"kind":"trial","key":format!("ra_{}", "a".repeat(64)),
                "run_id":Uuid::new_v4()},
            "request":{"action":"prepare_codex","model":"test"},
        });
        assert!(serde_json::from_value::<JsonObject<PlanCommand>>(command.clone()).is_ok());
        command["authorization"]["owner_id"] = json!(Uuid::new_v4());
        assert!(serde_json::from_value::<JsonObject<PlanCommand>>(command).is_err());
    }
}
