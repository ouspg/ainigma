//! The API keeps one catalog snapshot and connection flow per live operator.
use std::{
    collections::HashMap,
    env,
    sync::{Arc, Mutex as StateLock},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use tokio::{
    sync::{Mutex, OnceCell},
    task::JoinSet,
    time::timeout,
};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    catalog::Catalog,
    chat::Turns,
    error::Error,
    subscription::{Callback, Subscription},
};

pub(crate) const LOCAL_ORIGIN: &str = "http://localhost:55410";
const MAX_ACTIVE_OPERATORS: usize = 512;
// Keep active callbacks (ten minutes) and duplicate-turn history alive.
const OPERATOR_IDLE: Duration = Duration::from_secs(15 * 60);

#[derive(Clone, Default)]
pub struct Access {
    browser: Option<Arc<BrowserConfig>>,
    operators: Arc<StateLock<HashMap<Uuid, OperatorState>>>,
}

struct BrowserConfig {
    db: PgPool,
    origin: String,
    callback: Option<Callback>,
}

struct OperatorState {
    last_used: Instant,
    controls: Arc<Controls>,
}

pub struct Controls {
    pub managed: Option<Manager>,
    pub compatible_turns: Turns,
}

impl Access {
    pub fn new(db: &PgPool, origin: &str, external: bool) -> Result<Self, &'static str> {
        let callback = Callback::parse(
            env::var_os("RANGE_CHATGPT_CALLBACK_PORT").as_deref(),
            env::var_os("RANGE_CHATGPT_CALLBACK_LISTEN_PORT").as_deref(),
        )?;
        Ok(Self::configured(db, origin, external, callback))
    }

    fn configured(db: &PgPool, origin: &str, external: bool, callback: Option<Callback>) -> Self {
        // A separately provisioned snapshot remains read-only. Never shadow
        // its provider IDs with a local subscription.
        // A loopback console can discover an ephemeral port. An HTTPS console
        // needs a fixed browser port for the operator's SSH forward.
        let browser = reqwest::Url::parse(origin).is_ok_and(|url| {
            (url.scheme() == "http"
                && matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")))
                || (url.scheme() == "https" && callback.is_some())
        });
        let browser = (!external && browser).then(|| {
            Arc::new(BrowserConfig {
                db: db.clone(),
                origin: origin.to_owned(),
                callback,
            })
        });
        Self {
            browser,
            operators: Arc::default(),
        }
    }

    pub async fn drain(&self) -> Result<(), &'static str> {
        let live = std::mem::take(
            &mut *self
                .operators
                .lock()
                .map_err(|_| "subscription state lost")?,
        );
        let mut tasks = JoinSet::new();
        for state in live.into_values() {
            if let Some(manager) = &state.controls.managed {
                let subscription = manager.subscription.clone();
                tasks.spawn(async move { subscription.drain().await });
            }
        }
        let mut result = Ok(());
        while let Some(join) = tasks.join_next().await {
            if !matches!(join, Ok(Ok(()))) {
                result = Err("subscription shutdown deadline reached");
            }
        }
        result
    }

    // The caller supplies the identity resolved from a verified operator
    // session. Retain the same controls while a request still references them.
    pub fn controls(&self, user: Uuid) -> Result<Arc<Controls>, Error> {
        let mut operators = self.operators.lock().map_err(|_| Error::Internal)?;
        let now = Instant::now();
        operators.retain(|_, state| {
            now.duration_since(state.last_used) < OPERATOR_IDLE
                || Arc::strong_count(&state.controls) > 1
        });
        if let Some(state) = operators.get_mut(&user) {
            state.last_used = now;
            return Ok(state.controls.clone());
        }
        if operators.len() >= MAX_ACTIVE_OPERATORS {
            return Err(Error::Throttled);
        }
        let managed = self
            .browser
            .as_ref()
            .map(|config| {
                Subscription::new(
                    config.db.clone(),
                    user,
                    config.origin.clone(),
                    config.callback,
                )
                .map(Manager::new)
            })
            .transpose()
            .map_err(|_| Error::Unavailable)?;
        let controls = Arc::new(Controls {
            managed,
            compatible_turns: Turns::default(),
        });
        operators.insert(
            user,
            OperatorState {
                last_used: now,
                controls: controls.clone(),
            },
        );
        Ok(controls)
    }
}

pub struct Manager {
    pub subscription: Subscription,
    pub turns: Turns,
    snapshot: Mutex<Arc<OnceCell<(u64, Catalog)>>>,
}

impl Manager {
    fn new(subscription: Subscription) -> Self {
        Self {
            subscription,
            turns: Turns::default(),
            snapshot: Mutex::default(),
        }
    }

    // The operator explicitly refreshes discovery. Never let a response from
    // an old grant become the snapshot for a new one.
    pub async fn catalog(&self) -> Result<Catalog, Error> {
        let slot = {
            let mut slot = self.snapshot.lock().await;
            if slot
                .get()
                .is_some_and(|(version, _)| *version != self.subscription.generation())
            {
                *slot = Arc::default();
            }
            slot.clone()
        };
        let (version, catalog) = slot
            .get_or_init(|| Catalog::discover(&self.subscription))
            .await;
        if *version != self.subscription.generation()
            || !Arc::ptr_eq(&slot, &*self.snapshot.lock().await)
        {
            return Err(Error::Unavailable);
        }
        Ok(catalog.clone())
    }
}

fn object<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(d: D) -> Result<T, D::Error> {
    crate::model::JsonObject::<T>::deserialize(d).map(|object| object.0)
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexAuth {
    #[schema(pattern = "^chatgpt$")]
    pub(crate) auth_mode: String,
    #[serde(rename = "OPENAI_API_KEY", deserialize_with = "Option::deserialize")]
    #[schema(required = true, nullable = true)]
    pub(crate) openai_api_key: Option<String>,
    #[serde(deserialize_with = "object")]
    pub(crate) tokens: CodexTokens,
    pub(crate) last_refresh: String,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexTokens {
    pub(crate) id_token: String,
    pub(crate) access_token: String,
    pub(crate) refresh_token: String,
    #[serde(deserialize_with = "object")]
    pub(crate) oauth_provenance: CodexOAuthProvenance,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) login_owner_id: Option<String>,
    pub(crate) account_id: String,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CodexOAuthProvenance {
    pub(crate) issuer: String,
    pub(crate) client_id: String,
}

#[derive(Clone, Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum ConnectionCommand {
    Connect {},
    Refresh {},
    Disconnect {},
    Import {
        #[serde(deserialize_with = "object")]
        auth: Box<CodexAuth>,
    },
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

impl ConnectionCommand {
    pub async fn execute(self, manager: &Manager, token: &str) -> Result<ConnectionResult, Error> {
        let _permit = manager.subscription.begin_update()?;
        let mut result = ConnectionResult {
            continue_url: None,
            revocation_unconfirmed: false,
        };
        let subscription = &manager.subscription;
        match self {
            Self::Connect {} => {
                let url = subscription.connect(token).await?;
                if !continuation(&url) {
                    return Err(Error::Internal);
                }
                result.continue_url = Some(url);
                return Ok(result);
            }
            Self::Refresh {} => {}
            Self::Disconnect {} => {
                result.revocation_unconfirmed = !subscription.disconnect(token).await?
            }
            Self::Import { auth } => subscription.import(token, auth).await?,
        }
        *manager.snapshot.lock().await = Arc::default();
        // A provider outage should appear as a catalog status, even when the
        // preceding credential change already committed.
        timeout(Duration::from_secs(11), manager.catalog())
            .await
            .map_err(|_| Error::Unavailable)??;
        Ok(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn operators_have_independent_connection_and_turn_state() {
        let owner = Uuid::new_v4();
        let db = PgPool::connect_lazy("postgresql://localhost/unused").unwrap();
        let callback = Callback::parse(Some("55411".as_ref()), Some("882".as_ref())).unwrap();
        let https = "https://range.example.test";
        for (origin, external, ports) in [
            (LOCAL_ORIGIN, true, None),
            ("http://range.example.test", false, callback),
            (https, false, None),
            (https, true, callback),
        ] {
            let access = Access::configured(&db, origin, external, ports);
            assert!(access.controls(owner).ok().unwrap().managed.is_none());
            assert!(
                access
                    .controls(Uuid::new_v4())
                    .ok()
                    .unwrap()
                    .managed
                    .is_none()
            );
        }
        let local = Access::configured(&db, "http://localhost:59412", false, None);
        assert!(local.controls(owner).ok().unwrap().managed.is_some());
        let access = Access::configured(&db, https, false, callback);
        let first = access.controls(owner).ok().unwrap();
        assert!(Arc::ptr_eq(&first, &access.controls(owner).ok().unwrap()));
        let second = access.controls(Uuid::new_v4()).ok().unwrap();
        let manager = first.managed.as_ref().unwrap();
        let independent = second.managed.as_ref().unwrap();
        let request = Uuid::new_v4();
        let _first_turn = first.compatible_turns.begin(request).ok().unwrap();
        let _second_turn = second.compatible_turns.begin(request).ok().unwrap();
        let turn = manager.subscription.watch().ok().unwrap();
        let second_turn = independent.subscription.watch().ok().unwrap();
        let _busy = manager.subscription.begin_update().ok().unwrap();
        assert!(turn.has_changed().unwrap());
        assert!(!second_turn.has_changed().unwrap());
        assert!(matches!(
            manager.subscription.watch(),
            Err(Error::Unavailable)
        ));
        assert!(matches!(
            manager.subscription.begin_update(),
            Err(Error::Unavailable)
        ));
    }

    #[test]
    fn submitted_objects_accept_a_nullable_login_owner_but_never_arrays() {
        let mut input = serde_json::json!({"action":"import","auth":{
            "auth_mode":"chatgpt","OPENAI_API_KEY":null,
            "tokens":{"id_token":"a.b.c","access_token":"d.e.f","refresh_token":"fixture",
                "login_owner_id":null,"account_id":"fixture",
                "oauth_provenance":{"issuer":"https://auth.openai.com","client_id":"oaiapp_fixture"}},
            "last_refresh":"2026-12-15T12:34:56.123456Z"
        }});
        assert!(serde_json::from_value::<ConnectionCommand>(input.clone()).is_ok());
        input["auth"]["tokens"]["oauth_provenance"] =
            serde_json::json!(["https://auth.openai.com", "oaiapp_fixture"]);
        assert!(serde_json::from_value::<ConnectionCommand>(input).is_err());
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
}
