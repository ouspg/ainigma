//! Only the trusted host uses these calls. Neither secret values nor their
//! Vault identifiers are part of the HTTP API or of the model catalog.
use std::io::{self, IsTerminal, Read, Write};
use std::os::fd::AsFd;
use std::time::Duration;

use rustix::fs::{FileType, fstat};
use serde::Deserialize;
use serde_json::json;
use sqlx::{PgPool, Postgres, pool::PoolConnection};
use tokio::time::timeout;
use uuid::Uuid;

use crate::{compatible, connection, error::Error, model::JsonObject};

const MAX_PROFILE: usize = 256 * 1024;
const MAX_FRAME: usize = 2 * 1024 * 1024;
const CHATGPT: &str = "chatgpt";

pub enum Vault {
    Database(PgPool),
    #[cfg(test)]
    Fixture(Option<String>),
}

// Check the actual session before sending either secret. A check inside
// the function would be too late for bind logs. Require the same protection
// before reading a refresh token that might be spent by the next request.
async fn private_connection(db: &PgPool) -> Result<PoolConnection<Postgres>, Error> {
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
    Read {},
    Write {
        #[serde(deserialize_with = "Option::deserialize")]
        expected: Option<String>,
        profile: String,
    },
}

fn valid_profile(text: &str) -> bool {
    text.len() <= MAX_PROFILE
        && matches!(
            serde_json::from_str::<serde_json::Value>(text),
            Ok(serde_json::Value::Object(_))
        )
}

async fn exchange(vault: &Vault, owner: Uuid, bytes: &[u8]) -> Result<Vec<u8>, Error> {
    let JsonObject(request): JsonObject<Request> =
        serde_json::from_slice(bytes).map_err(|_| Error::InvalidInput)?;
    let result = match request {
        Request::Read {} => {
            let profile = vault.read(owner, CHATGPT).await?;
            if profile.as_deref().is_some_and(|s| !valid_profile(s)) {
                return Err(Error::Unavailable);
            }
            json!({"profile":profile})
        }
        Request::Write { expected, profile } => {
            if !valid_profile(&profile) || expected.as_deref().is_some_and(|s| !valid_profile(s)) {
                return Err(Error::InvalidInput);
            }
            let saved = vault
                .write(owner, CHATGPT, &profile, expected.as_deref())
                .await?;
            json!({"saved":saved})
        }
    };
    serde_json::to_vec(&result).map_err(|_| Error::Internal)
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
    let owner = connection::Access::from_env()?
        .owner
        .filter(|o| !o.is_nil())
        .ok_or("RANGE_CATALOG_OWNER is required")?;
    match args {
        [cmd] if cmd == "vault-chatgpt" => {
            if !pipe(io::stdin()) || !pipe(io::stdout()) {
                return Err("private subscription pipes required");
            }
            let input = read_input(MAX_FRAME)?;
            let vault = Vault::Database(ainigma_range_api::database().await?);
            let output = exchange(&vault, owner, &input)
                .await
                .map_err(|_| "subscription vault unavailable")?;
            io::stdout()
                .lock()
                .write_all(&output)
                .map_err(|_| "subscription reply failed")
        }
        [cmd, id, flags @ ..]
            if cmd == "vault-compatible" && (flags.is_empty() || flags == ["--rotate"]) =>
        {
            if io::stdin().is_terminal() {
                return Err("supply the provider key on standard input from a private source");
            }
            let mut input = read_input(4097)?;
            if input.last() == Some(&b'\n') {
                input.pop();
            }
            let key = String::from_utf8(input).map_err(|_| "invalid provider key")?;
            let vault = Vault::Database(ainigma_range_api::database().await?);
            compatible::provision(&vault, owner, id, key, !flags.is_empty())
                .await
                .map_err(|error| match error {
                    Error::Conflict => {
                        "provider already configured, base changed, or concurrent update"
                    }
                    Error::InvalidInput => "invalid provider profile or key",
                    _ => "unable to verify provider key in Vault",
                })
        }
        _ => Err("invalid vault command"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn subscription_protocol_is_fixed_and_requires_an_explicit_previous_value() {
        let owner = Uuid::new_v4();
        let store = Vault::Fixture(None);
        assert!(
            exchange(&store, owner, br#"{"action":"read"}"#)
                .await
                .is_ok_and(|r| r == br#"{"profile":null}"#)
        );
        for request in [
            r#"{"action":"read","provider":"other"}"#,
            r#"{"action":"read","owner":"other"}"#,
            r#"{"action":"write","profile":"{}"}"#,
            r#"{"action":"write","expected":null,"profile":"[]"}"#,
            r#"{"action":"write","expected":"[]","profile":"{}"}"#,
            r#"["read"]"#,
        ] {
            assert!(matches!(
                exchange(&store, owner, request.as_bytes()).await,
                Err(Error::InvalidInput)
            ));
        }
        assert!(!valid_profile(&format!(
            r#"{{"value":"{}"}}"#,
            "a".repeat(MAX_PROFILE)
        )));
    }
}
