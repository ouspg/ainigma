//! An operator selects a named, host-provisioned connection. The browser never
//! supplies an address, credential, or HTTP options to the provider client.
mod provider;
mod storage;

use std::{
    collections::BTreeMap,
    env,
    path::Path,
    sync::{Arc, Mutex, RwLock},
    time::Instant,
};

use serde::{Deserialize, Serialize};
use tokio::sync::Semaphore;
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{catalog::valid_name, error::Error, model::JsonObject, vault::Vault};
pub use provider::Completion;
use provider::Profile;
use storage::{Entry, Storage};

#[derive(Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum CompatibleCommand {
    Save {
        #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
        profile: String,
        #[schema(pattern = "^[a-zA-Z0-9+._()-](?:[a-zA-Z0-9 +._()-]{0,126}[a-zA-Z0-9+._()-])?$")]
        name: String,
    },
    Refresh {
        #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
        profile: String,
    },
    Remove {
        #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
        profile: String,
    },
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleCatalog {
    #[schema(max_items = 8)]
    pub profiles: Vec<CompatibleProfile>,
    #[schema(max_items = 8)]
    pub endpoints: Vec<CompatibleEndpoint>,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleProfile {
    #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
    pub id: String,
    #[schema(max_length = 512)]
    pub base_url: String,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleEndpoint {
    #[schema(pattern = "^compatible-[a-z0-9][a-z0-9._-]{0,31}$")]
    pub id: String,
    #[schema(pattern = "^[a-zA-Z0-9+._()-](?:[a-zA-Z0-9 +._()-]{0,126}[a-zA-Z0-9+._()-])?$")]
    pub name: String,
    #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
    pub profile: String,
    #[schema(max_items = 256)]
    pub models: Vec<CompatibleModel>,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleModel {
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")]
    pub id: String,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")]
    pub name: String,
    #[schema(max_items = 16)]
    pub efforts: Vec<String>,
}

#[derive(Clone, Default)]
pub struct Service(Option<Arc<Host>>);

struct Host {
    owner: Uuid,
    vault: Vault,
    profiles: BTreeMap<String, Profile>,
    storage: Storage,
    entries: RwLock<Arc<Vec<Entry>>>,
    writer: Arc<Semaphore>,
    requests: Semaphore,
    chat: Semaphore,
    recent: Mutex<BTreeMap<Uuid, Instant>>,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Credential {
    base_url: String,
    api_key: String,
}

impl Credential {
    fn parse(value: &str, profile: &Profile) -> Result<Self, Error> {
        let JsonObject(stored): JsonObject<Self> =
            serde_json::from_str(value).map_err(|_| Error::InvalidInput)?;
        if stored.base_url != profile.base_url() {
            return Err(Error::Conflict);
        }
        Ok(stored)
    }
}

/// A host can only provision a declared endpoint. Re-running after a lost
/// response is safe, and rotation cannot change the approved destination.
pub async fn provision(
    vault: &Vault,
    owner: Uuid,
    id: &str,
    key: String,
    rotate: bool,
) -> Result<(), Error> {
    let path = env::var_os("RANGE_COMPATIBLE_FILE").ok_or(Error::InvalidInput)?;
    let profile = Storage::approved(Path::new(&path), owner, id)?;
    provider::validate_key(&key)?;
    let provider = format!("compatible-{id}");
    let previous = vault.read(owner, &provider).await?;
    if let Some(raw) = &previous {
        let stored = Credential::parse(raw, &profile)?;
        if stored.api_key == key {
            return Ok(());
        }
        if !rotate {
            return Err(Error::Conflict);
        }
    } else if rotate {
        return Err(Error::NotFound);
    }
    let value = serde_json::to_string(&Credential {
        base_url: profile.base_url().to_owned(),
        api_key: key,
    })
    .map_err(|_| Error::Internal)?;
    if !vault
        .write(owner, &provider, &value, previous.as_deref())
        .await?
    {
        return Err(Error::Conflict);
    }
    if vault.read(owner, &provider).await?.as_ref() != Some(&value) {
        return Err(Error::Unavailable);
    }
    Ok(())
}

impl Host {
    async fn authorized(&self, id: &str, profile: &Profile) -> Result<provider::Authorized, Error> {
        let raw = self
            .vault
            .read(self.owner, &format!("compatible-{id}"))
            .await?
            .ok_or(Error::Unavailable)?;
        let stored = Credential::parse(&raw, profile).map_err(|_| Error::Unavailable)?;
        profile
            .authorize(stored.api_key)
            .map_err(|_| Error::Unavailable)
    }

    fn snapshot(&self) -> Result<Arc<Vec<Entry>>, Error> {
        self.entries
            .read()
            .map(|state| Arc::clone(&state))
            .map_err(|_| Error::Internal)
    }

    fn catalog(&self, entries: &[Entry]) -> CompatibleCatalog {
        CompatibleCatalog {
            profiles: self
                .profiles
                .iter()
                .map(|(id, profile)| CompatibleProfile {
                    id: id.clone(),
                    base_url: profile.base_url().to_owned(),
                })
                .collect(),
            endpoints: entries
                .iter()
                .map(|entry| {
                    let profile = &self.profiles[&entry.profile];
                    CompatibleEndpoint {
                        id: format!("compatible-{}", entry.profile),
                        name: entry.name.clone(),
                        profile: entry.profile.clone(),
                        models: entry
                            .models
                            .iter()
                            .map(|id| CompatibleModel {
                                id: id.clone(),
                                name: id.clone(),
                                efforts: profile.efforts(id).to_vec(),
                            })
                            .collect(),
                    }
                })
                .collect(),
        }
    }
}

impl Service {
    pub fn from_env(owner: Option<Uuid>, vault: Vault) -> Result<Self, &'static str> {
        let Some(path) = env::var_os("RANGE_COMPATIBLE_FILE") else {
            return Ok(Self::default());
        };
        let owner = owner.ok_or("RANGE_COMPATIBLE_FILE requires RANGE_CATALOG_OWNER")?;
        Self::open(Path::new(&path), owner, vault)
            .map_err(|_| "invalid or inaccessible compatible profiles or endpoint state")
    }

    fn open(path: &Path, owner: Uuid, vault: Vault) -> Result<Self, Error> {
        let (storage, profiles) = Storage::open(path, owner)?;
        let entries = storage.load(owner, &profiles)?;
        Ok(Self(Some(Arc::new(Host {
            owner,
            vault,
            profiles,
            storage,
            entries: RwLock::new(Arc::new(entries)),
            writer: Arc::new(Semaphore::new(1)),
            requests: Semaphore::new(4),
            chat: Semaphore::new(1),
            recent: Mutex::default(),
        }))))
    }

    fn host(&self, user: Uuid) -> Result<&Arc<Host>, Error> {
        self.0
            .as_ref()
            .filter(|host| host.owner == user)
            .ok_or(Error::Forbidden)
    }

    pub fn list(&self, user: Uuid) -> Result<Option<CompatibleCatalog>, Error> {
        if self.0.is_none() {
            return Ok(None);
        }
        let host = self.host(user)?;
        Ok(Some(host.catalog(&host.snapshot()?)))
    }

    pub async fn apply(
        &self,
        user: Uuid,
        command: CompatibleCommand,
    ) -> Result<CompatibleCatalog, Error> {
        let host = self.host(user)?;
        let before = host.snapshot()?;
        let (id, name) = match command {
            CompatibleCommand::Save { profile, name } => {
                if !valid_name(&name) {
                    return Err(Error::InvalidInput);
                }
                (profile, Some(name))
            }
            CompatibleCommand::Refresh { profile } => {
                let entry = before
                    .iter()
                    .find(|e| e.profile == profile)
                    .ok_or(Error::NotFound)?;
                (profile, Some(entry.name.clone()))
            }
            CompatibleCommand::Remove { profile } => (profile, None),
        };
        let profile = host.profiles.get(&id).ok_or(Error::InvalidInput)?;
        let mut next = before.as_ref().clone();
        next.retain(|entry| entry.profile != id);
        if let Some(name) = name {
            let _slot = host.requests.try_acquire().map_err(|_| Error::Throttled)?;
            let models = host.authorized(&id, profile).await?.discover().await?;
            next.push(Entry {
                profile: id,
                base_url: profile.base_url().to_owned(),
                name,
                models,
            });
            next.sort_by(|a, b| a.profile.cmp(&b.profile));
        }

        // A late discovery cannot silently undo a concurrent removal or rename.
        // Keep the writer permit in the worker if the HTTP caller disconnects.
        let writer = Arc::clone(&host.writer)
            .try_acquire_owned()
            .map_err(|_| Error::Conflict)?;
        if !Arc::ptr_eq(&before, &host.snapshot()?) {
            return Err(Error::Conflict);
        }
        let host = Arc::clone(host);
        tokio::task::spawn_blocking(move || {
            let _writer = writer;
            host.storage.replace(host.owner, &next)?;
            let next = Arc::new(next);
            *host.entries.write().map_err(|_| Error::Internal)? = Arc::clone(&next);
            // After rename the live view must track the visible file even if
            // durability cannot be confirmed. A retry can confirm it again.
            host.storage.sync()?;
            Ok(host.catalog(&next))
        })
        .await
        .map_err(|_| Error::Internal)?
    }

    /// One in-flight turn per owner, twelve turns per minute and no duplicate
    /// request IDs within ten minutes, including failed or cancelled turns.
    pub fn begin_chat(
        &self,
        user: Uuid,
        request: Uuid,
    ) -> Result<tokio::sync::SemaphorePermit<'_>, Error> {
        let host = self.host(user)?;
        let permit = host.chat.try_acquire().map_err(|_| Error::Throttled)?;
        let mut recent = host.recent.lock().map_err(|_| Error::Internal)?;
        let now = Instant::now();
        recent.retain(|_, at| now.duration_since(*at).as_secs() < 600);
        if recent.contains_key(&request) {
            return Err(Error::Conflict);
        }
        if recent
            .values()
            .filter(|at| now.duration_since(**at).as_secs() < 60)
            .count()
            >= 12
        {
            return Err(Error::Throttled);
        }
        recent.insert(request, now);
        Ok(permit)
    }

    pub async fn complete(
        &self,
        user: Uuid,
        provider: &str,
        model: &str,
        prompt: &str,
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let host = self.host(user)?;
        let id = provider
            .strip_prefix("compatible-")
            .ok_or(Error::InvalidInput)?;
        let profile = host.profiles.get(id).ok_or(Error::NotFound)?;
        let enabled = host
            .snapshot()?
            .iter()
            .any(|entry| entry.profile == id && entry.models.iter().any(|m| m == model));
        if !enabled {
            return Err(Error::NotFound);
        }
        if effort.is_some_and(|value| !profile.efforts(model).iter().any(|e| e == value))
            || prompt.len() > 32768
            || prompt.trim().is_empty()
        {
            return Err(Error::InvalidInput);
        }
        let _slot = host.requests.try_acquire().map_err(|_| Error::Throttled)?;
        host.authorized(id, profile)
            .await?
            .complete(model, prompt, effort)
            .await
    }
}

#[cfg(test)]
mod tests;
