//! One operator's ChatGPT subscription. The Vault profile is the only durable
//! state. Model clients receive a short-lived access grant, never a refresh token.
mod browser;
mod oauth;

use std::{
    ffi::OsStr,
    net::Ipv4Addr,
    num::NonZeroU16,
    os::unix::net::UnixListener,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use secrecy::{ExposeSecret, SecretString};
use serde::{Deserialize, Deserializer, Serialize};
use sqlx::PgPool;
use tokio::{
    net::TcpListener,
    sync::{Mutex, watch},
    task::JoinSet,
};
use uuid::Uuid;

use crate::{
    connection::CodexAuth,
    error::Error,
    model::{JsonObject, present},
    routes,
    vault::Vault,
};
use oauth::{Authorization, Credentials, Grant};

pub(crate) const PROVIDER: &str = "chatgpt";
pub(crate) const MAX_PROFILE: usize = 256 * 1024;

pub(crate) enum Access {
    Plan(SecretString),
    Codex {
        token: SecretString,
        account_id: String,
    },
}

impl Access {
    pub(crate) fn token(&self) -> &SecretString {
        match self {
            Self::Plan(token) | Self::Codex { token, .. } => token,
        }
    }

    pub(crate) fn account_id(&self) -> Option<&str> {
        match self {
            Self::Plan(_) => None,
            Self::Codex { account_id, .. } => Some(account_id),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AccessError {
    SignInRequired,
    ConsentRequired,
    Limited,
    Unavailable,
}

// A remote browser forwards its own loopback port to the API's loopback
// listener. The API never accepts an address or redirect from the browser.
#[derive(Clone, Copy)]
pub(crate) struct Callback {
    browser: NonZeroU16,
    listen: NonZeroU16,
}

impl Callback {
    pub(crate) fn parse(
        browser: Option<&OsStr>,
        listen: Option<&OsStr>,
    ) -> Result<Option<Self>, &'static str> {
        let port = |value: &OsStr| value.to_str()?.parse::<NonZeroU16>().ok();
        let Some(browser) = browser else {
            return if listen.is_some() {
                Err("RANGE_CHATGPT_CALLBACK_LISTEN_PORT requires RANGE_CHATGPT_CALLBACK_PORT")
            } else {
                Ok(None)
            };
        };
        let browser = port(browser).ok_or("invalid RANGE_CHATGPT_CALLBACK_PORT")?;
        let listen = match listen {
            Some(value) => port(value).ok_or("invalid RANGE_CHATGPT_CALLBACK_LISTEN_PORT")?,
            None => browser,
        };
        Ok(Some(Self { browser, listen }))
    }
}

#[derive(Clone)]
pub(crate) struct Subscription {
    core: Arc<Core>,
    listener: Arc<Mutex<JoinSet<()>>>,
    callback: Option<Callback>,
}

struct Core {
    db: PgPool,
    vault: Vault,
    owner: Uuid,
    home: String,
    provider: oauth::Provider,
    changes: watch::Sender<()>,
    updating: Mutex<()>,
    generation: AtomicU64,
    flow: AtomicU64,
}

impl Subscription {
    pub(crate) fn new(
        db: PgPool,
        owner: Uuid,
        origin: String,
        callback: Option<Callback>,
    ) -> Result<Self, &'static str> {
        let url = reqwest::Url::parse(&origin).map_err(|_| "invalid range origin")?;
        if owner.is_nil()
            || url.origin().ascii_serialization() != origin
            || origin.contains(['"', '<', '>', '&'])
        {
            return Err("invalid subscription owner or origin");
        }
        Ok(Self {
            core: Arc::new(Core {
                vault: Vault::Database(db.clone()),
                db,
                owner,
                home: format!("{origin}/#catalog"),
                provider: oauth::Provider::new()?,
                changes: watch::Sender::new(()),
                updating: Mutex::default(),
                generation: AtomicU64::new(0),
                flow: AtomicU64::new(0),
            }),
            listener: Arc::new(Mutex::new(JoinSet::new())),
            callback,
        })
    }

    pub(crate) fn generation(&self) -> u64 {
        self.core.generation.load(Ordering::Acquire)
    }

    pub(crate) fn watch(&self) -> Result<watch::Receiver<()>, Error> {
        let _idle = self
            .core
            .updating
            .try_lock()
            .map_err(|_| Error::Unavailable)?;
        Ok(self.core.changes.subscribe())
    }

    pub(crate) fn begin_update(&self) -> Result<tokio::sync::MutexGuard<'_, ()>, Error> {
        self.core.begin_update()
    }

    // Called after the HTTP server stops accepting work. Invalidate callbacks
    // still waiting for the permit and let any in-flight rotation commit.
    pub(crate) async fn drain(&self) -> Result<(), Error> {
        self.core.flow.fetch_add(1, Ordering::AcqRel);
        self.listener.lock().await.shutdown().await;
        writer_with_timeout(self.core.owner, Duration::from_secs(60))
            .await
            .map(drop)
    }

    pub(crate) async fn connect(&self, operator_token: &str) -> Result<String, Error> {
        let _writer = writer(self.core.owner).await?;
        let core = &self.core;
        routes::revalidate(&core.db, operator_token, core.owner).await?;
        let record = core.read().await?;
        if record.raw.is_none() {
            core.save(&record).await?;
        }
        let id = core.flow.fetch_add(1, Ordering::AcqRel) + 1;
        let mut listener = self.listener.lock().await;
        listener.shutdown().await;
        let port = self.callback.map_or(0, |ports| ports.listen.get());
        let socket = TcpListener::bind((Ipv4Addr::LOCALHOST, port))
            .await
            .map_err(|_| Error::Unavailable)?;
        browser::start(
            &mut listener,
            core.clone(),
            operator_token.into(),
            id,
            &record.profile,
            socket,
            self.callback.map(|ports| ports.browser),
        )
    }

    pub(crate) async fn disconnect(&self, operator_token: &str) -> Result<bool, Error> {
        let writer = writer(self.core.owner).await?;
        let core = self.core.clone();
        routes::revalidate(&core.db, operator_token, core.owner).await?;
        core.flow.fetch_add(1, Ordering::AcqRel);
        self.listener.lock().await.shutdown().await;
        let mut record = core.read().await?;
        let Some(credentials) = record.profile.credentials.take() else {
            return Ok(true);
        };
        if credentials.is_codex() {
            record.profile.client_id = None;
            record.profile.subject = None;
        }
        // Forget locally even when the provider is unreachable. Finish the
        // bounded save and revocation if the management request disconnects.
        tokio::spawn(async move {
            let _writer = writer;
            core.save(&record).await?;
            Ok(credentials.revoke(&core.provider).await)
        })
        .await
        .map_err(|_| Error::Unavailable)?
    }

    pub(crate) async fn import(
        &self,
        operator_token: &str,
        auth: Box<CodexAuth>,
    ) -> Result<(), Error> {
        let core = &self.core;
        let flow = core.flow.load(Ordering::Acquire);
        routes::revalidate(&core.db, operator_token, core.owner).await?;
        // Validate the submitted grant before competing for the writer permit.
        // No API key, account metadata or unverified input is stored.
        let credentials = core.provider.import(*auth).await?;
        let _writer = writer(core.owner).await?;
        if core.flow.load(Ordering::Acquire) != flow {
            return Err(Error::Conflict);
        }
        let mut record = core.read().await?;
        routes::revalidate(&core.db, operator_token, core.owner).await?;
        core.flow.fetch_add(1, Ordering::AcqRel);
        self.listener.lock().await.shutdown().await;
        record.profile.client_id = Some(credentials.client_id.clone());
        record.profile.subject = Some(credentials.subject.clone());
        record.profile.consent_required = None;
        record.profile.credentials = Some(credentials);
        core.save(&record).await
    }

    pub(crate) async fn access(&self) -> Result<Access, AccessError> {
        self.versioned_access().await.1
    }

    // Sample the generation while the writer permit still covers this read.
    // A concurrent login cannot tag an older grant with the new generation.
    pub(crate) async fn versioned_access(&self) -> (u64, Result<Access, AccessError>) {
        let Ok(permit) = writer(self.core.owner).await else {
            return (self.generation(), Err(AccessError::Unavailable));
        };
        let permit = Arc::new(permit);
        let access = self.access_locked(permit.clone()).await;
        (self.generation(), access)
    }

    async fn access_locked(&self, writer: Arc<UnixListener>) -> Result<Access, AccessError> {
        let core = self.core.clone();
        let mut record = core.read().await.map_err(|_| AccessError::Unavailable)?;
        let Some(saved) = record.profile.credentials.take() else {
            return Err(if record.profile.consent_required.is_some() {
                AccessError::ConsentRequired
            } else {
                AccessError::SignInRequired
            });
        };
        if saved.expires_at > oauth::now_ms() + 120_000 {
            return saved.access(&core.provider).await;
        }
        // The caller can cancel, but once a rotating token is spent its
        // replacement must reach Vault before another process can refresh.
        tokio::spawn(async move {
            let _writer = writer;
            let result = match saved.refresh(&core.provider).await {
                Ok(Grant::Enabled(credentials)) => {
                    record.profile.credentials = Some(credentials);
                    Ok(())
                }
                Ok(Grant::ConsentRequired(_)) => {
                    record.profile.consent_required = Some(true);
                    Err(AccessError::ConsentRequired)
                }
                Err(AccessError::SignInRequired) => Err(AccessError::SignInRequired),
                Err(other) => return Err(other),
            };
            core.save(&record)
                .await
                .map_err(|_| AccessError::Unavailable)?;
            result?;
            record
                .profile
                .credentials
                .as_ref()
                .ok_or(AccessError::Unavailable)?
                .access(&core.provider)
                .await
        })
        .await
        .map_err(|_| AccessError::Unavailable)?
    }
}

// A local process may also need to renew the same grant. The abstract socket
// is only a single-writer permit, with no messages or filesystem state. No
// database connection or transaction spans a request to the issuer.
async fn writer(owner: Uuid) -> Result<UnixListener, Error> {
    writer_with_timeout(owner, Duration::from_secs(5)).await
}

// Schema generation works on other Unix hosts. Credential writes require the
// Linux cross-process lock and must fail closed if it is unavailable.
#[cfg(not(target_os = "linux"))]
async fn writer_with_timeout(_: Uuid, _: Duration) -> Result<UnixListener, Error> {
    Err(Error::Unavailable)
}

#[cfg(target_os = "linux")]
async fn writer_with_timeout(owner: Uuid, deadline: Duration) -> Result<UnixListener, Error> {
    use std::os::{linux::net::SocketAddrExt, unix::net::SocketAddr};
    use tokio::time::{sleep, timeout};
    let address = SocketAddr::from_abstract_name(format!("ainigma-plan-{owner}"))
        .map_err(|_| Error::Unavailable)?;
    timeout(deadline, async {
        loop {
            match UnixListener::bind_addr(&address) {
                Ok(permit) => return Ok(permit),
                Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
                    sleep(Duration::from_millis(100)).await;
                }
                Err(_) => return Err(Error::Unavailable),
            }
        }
    })
    .await
    .map_err(|_| Error::Unavailable)?
}

fn credentials<'de, D: Deserializer<'de>>(d: D) -> Result<Option<Credentials>, D::Error> {
    JsonObject::deserialize(d).map(|JsonObject(value)| Some(value))
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Profile {
    host_id: String,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    client_id: Option<String>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    subject: Option<String>,
    #[serde(
        default,
        deserialize_with = "credentials",
        skip_serializing_if = "Option::is_none"
    )]
    credentials: Option<Credentials>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    consent_required: Option<bool>,
}

impl Profile {
    fn new() -> Self {
        Self {
            host_id: Uuid::new_v4().urn().to_string(),
            client_id: None,
            subject: None,
            credentials: None,
            consent_required: None,
        }
    }

    fn valid(&self) -> bool {
        Uuid::try_parse(&self.host_id).is_ok_and(|id| {
            id.get_version() == Some(uuid::Version::Random)
                && id.get_variant() == uuid::Variant::RFC4122
                && id.urn().to_string() == self.host_id
        }) && self
            .client_id
            .as_deref()
            .is_none_or(oauth::valid_registration)
            && self
                .subject
                .as_deref()
                .is_none_or(|subject| self.client_id.is_some() && oauth::opaque(subject, 255))
            && self.consent_required.is_none_or(|required| {
                required && self.subject.is_some() && self.credentials.is_none()
            })
            && self.credentials.as_ref().is_none_or(|tokens| {
                tokens.valid()
                    && Some(&tokens.client_id) == self.client_id.as_ref()
                    && Some(&tokens.subject) == self.subject.as_ref()
            })
    }

    fn register(&mut self, client: String, grant: Grant) -> Result<Outcome, Error> {
        let subject = match &grant {
            Grant::ConsentRequired(subject) => subject,
            Grant::Enabled(tokens) => &tokens.subject,
        };
        if self.client_id.as_deref().is_some_and(oauth::codex_client) {
            self.client_id = None;
            self.subject = None;
            self.consent_required = None;
        }
        if self
            .client_id
            .as_ref()
            .is_some_and(|known| known != &client)
            || self.subject.as_ref().is_some_and(|known| known != subject)
        {
            return Err(Error::Forbidden);
        }
        let welcome = self.subject.is_none() || self.consent_required.is_some();
        self.client_id = Some(client);
        self.subject = Some(subject.clone());
        match grant {
            Grant::Enabled(tokens) => {
                self.consent_required = None;
                self.credentials = Some(tokens);
                Ok(if welcome {
                    Outcome::Welcome
                } else {
                    Outcome::Connected
                })
            }
            Grant::ConsentRequired(_) => {
                self.consent_required = Some(true);
                self.credentials = None;
                Ok(Outcome::Disabled)
            }
        }
    }
}

enum Outcome {
    Welcome,
    Connected,
    Disabled,
}

struct Record {
    raw: Option<String>,
    profile: Profile,
}

fn parse_profile(text: &str) -> Option<Profile> {
    if text.len() > MAX_PROFILE {
        return None;
    }
    let JsonObject(profile): JsonObject<Profile> = serde_json::from_str(text).ok()?;
    profile.valid().then_some(profile)
}

pub(crate) fn valid_profile(text: &str) -> bool {
    parse_profile(text).is_some()
}

impl Core {
    // The browser callback and authenticated API commands invalidate pending
    // chat turns and must never commit a replacement registration concurrently.
    fn begin_update(&self) -> Result<tokio::sync::MutexGuard<'_, ()>, Error> {
        let permit = self.updating.try_lock().map_err(|_| Error::Unavailable)?;
        self.changes.send_replace(());
        Ok(permit)
    }

    async fn read(&self) -> Result<Record, Error> {
        let raw = self.vault.read(self.owner, PROVIDER).await?;
        let profile = match raw.as_deref() {
            None => Profile::new(),
            Some(value) => parse_profile(value).ok_or(Error::Unavailable)?,
        };
        Ok(Record { raw, profile })
    }

    async fn save(&self, record: &Record) -> Result<(), Error> {
        if !record.profile.valid() {
            return Err(Error::Internal);
        }
        let next = serde_json::to_string(&record.profile).map_err(|_| Error::Internal)?;
        if next.len() > MAX_PROFILE {
            return Err(Error::Unavailable);
        }
        let write = || {
            self.vault
                .write(self.owner, PROVIDER, &next, record.raw.as_deref())
        };
        let saved = match write().await {
            Ok(saved) => saved,
            Err(Error::Unavailable) => {
                // A missing reply is ambiguous. Reconcile only the CAS,
                // never a token exchange and never a conflicting peer write.
                let current = self.vault.read(self.owner, PROVIDER).await?;
                if current.as_ref() == Some(&next) {
                    true
                } else if current == record.raw {
                    write().await?
                } else {
                    false
                }
            }
            Err(error) => return Err(error),
        };
        if !saved {
            return Err(Error::Conflict);
        }
        self.generation.fetch_add(1, Ordering::Release);
        Ok(())
    }

    async fn authorize(
        &self,
        operator: &SecretString,
        id: u64,
        pending: &Authorization,
        client: String,
        code: String,
    ) -> Result<Outcome, Error> {
        let _update = self.begin_update()?;
        let _writer = writer(self.owner).await?;
        if self.flow.load(Ordering::Acquire) != id {
            return Err(Error::Closed);
        }
        routes::revalidate(&self.db, operator.expose_secret(), self.owner).await?;
        let mut record = self.read().await?;
        if record.profile.host_id != pending.host_id
            || record
                .profile
                .client_id
                .as_deref()
                .filter(|id| oauth::valid_client(id))
                != pending.client_id.as_deref()
        {
            return Err(Error::Conflict);
        }
        let grant = pending
            .exchange(&self.provider, &client, &code)
            .await
            .map_err(|_| Error::Unavailable)?;
        let outcome = record.profile.register(client, grant)?;
        routes::revalidate(&self.db, operator.expose_secret(), self.owner).await?;
        self.save(&record).await?;
        Ok(outcome)
    }
}

#[cfg(test)]
mod tests;
