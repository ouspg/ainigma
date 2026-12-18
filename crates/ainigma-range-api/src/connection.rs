//! The API owns the subscription and its public catalog. Only a live operator
//! session matching the configured owner may read or change either.
use std::{env, sync::Arc, time::Duration};

use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use tokio::{
    sync::{Mutex, OnceCell},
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

#[derive(Clone, Default)]
pub struct Access {
    pub(crate) owner: Option<Uuid>,
    managed: Option<Arc<Manager>>,
}

pub(crate) fn owner() -> Result<Option<Uuid>, &'static str> {
    env::var_os("RANGE_CATALOG_OWNER")
        .map(|value| {
            value
                .to_str()
                .and_then(|id| Uuid::try_parse(id).ok())
                .filter(|id| !id.is_nil())
                .ok_or("invalid RANGE_CATALOG_OWNER")
        })
        .transpose()
}

impl Access {
    pub fn new(db: &PgPool, origin: &str, external: bool) -> Result<Self, &'static str> {
        let callback = Callback::parse(
            env::var_os("RANGE_CHATGPT_CALLBACK_PORT").as_deref(),
            env::var_os("RANGE_CHATGPT_CALLBACK_LISTEN_PORT").as_deref(),
        )?;
        Self::configured(db, origin, external, owner()?, callback)
    }

    fn configured(
        db: &PgPool,
        origin: &str,
        external: bool,
        owner: Option<Uuid>,
        callback: Option<Callback>,
    ) -> Result<Self, &'static str> {
        // A separately provisioned snapshot remains read-only. Never shadow
        // its provider IDs with a local subscription.
        // The local console can discover an ephemeral port. An HTTPS console
        // needs a fixed browser port for the operator's SSH forward.
        let browser =
            origin == LOCAL_ORIGIN || (origin.starts_with("https://") && callback.is_some());
        let managed = owner
            .filter(|_| !external && browser)
            .map(|id| {
                Subscription::new(db.clone(), id, origin.to_owned(), callback)
                    .map(Manager::new)
                    .map(Arc::new)
            })
            .transpose()?;
        Ok(Self { owner, managed })
    }

    pub async fn drain(&self) -> Result<(), &'static str> {
        if let Some(manager) = &self.managed {
            manager
                .subscription
                .drain()
                .await
                .map_err(|_| "subscription shutdown deadline reached")?;
        }
        Ok(())
    }

    pub fn authorize(&self, user: Uuid) -> Result<Option<&Manager>, Error> {
        if self.owner.is_some_and(|id| id != user) {
            return Err(Error::Forbidden);
        }
        Ok(self.managed.as_deref())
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
                result.revocation_unconfirmed = !subscription.disconnect().await?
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
    async fn only_the_owner_can_manage_the_subscription() {
        let owner = Uuid::new_v4();
        let db = PgPool::connect_lazy("postgresql://localhost/unused").unwrap();
        let callback = Callback::parse(Some("55411".as_ref()), Some("882".as_ref())).unwrap();
        let https = "https://range.example.test";
        for (origin, external, ports) in [
            (LOCAL_ORIGIN, true, None),
            ("http://localhost:55400", false, callback),
            (https, false, None),
            (https, true, callback),
        ] {
            let access = Access::configured(&db, origin, external, Some(owner), ports).unwrap();
            assert!(matches!(access.authorize(owner), Ok(None)));
            assert!(matches!(
                access.authorize(Uuid::new_v4()),
                Err(Error::Forbidden)
            ));
        }
        let unowned = Access::configured(&db, https, false, None, callback).unwrap();
        assert!(matches!(unowned.authorize(owner), Ok(None)));
        let local = Access::configured(&db, LOCAL_ORIGIN, false, Some(owner), None).unwrap();
        assert!(matches!(local.authorize(owner), Ok(Some(_))));
        let access = Access::configured(&db, https, false, Some(owner), callback).unwrap();
        assert!(matches!(access.authorize(owner), Ok(Some(_))));
        assert!(matches!(
            access.authorize(Uuid::new_v4()),
            Err(Error::Forbidden)
        ));
        let manager = access.authorize(owner).ok().flatten().unwrap();
        let turn = manager.subscription.watch().ok().unwrap();
        let _busy = manager.subscription.begin_update().ok().unwrap();
        assert!(turn.has_changed().unwrap());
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
