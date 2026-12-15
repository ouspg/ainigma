//! The host owns discovery. Read only the public snapshot and validate every
//! replacement before exposing it to an authenticated operator.
use std::{
    collections::HashSet,
    hash::Hash,
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use time::OffsetDateTime;
use tokio::sync::Semaphore;
use utoipa::ToSchema;

use crate::{error::Error, files, model::JsonObject};

const MAX_BYTES: u64 = 128 * 1024 - 1;

#[derive(Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,63}$")]
#[serde(try_from = "String")]
pub struct CatalogId(pub(crate) String);

impl TryFrom<String> for CatalogId {
    type Error = &'static str;

    fn try_from(value: String) -> Result<Self, Self::Error> {
        if !token(&value, 64, b"._-") {
            return Err("invalid catalog ID");
        }
        Ok(Self(value))
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[schema(pattern = "^[a-zA-Z0-9+._()/-](?:[a-zA-Z0-9 +._()/-]{0,126}[a-zA-Z0-9+._()/-])?$")]
struct CatalogName(String);

#[derive(Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[schema(pattern = "^[a-z0-9][a-z0-9_-]{0,31}$")]
struct CatalogEffort(String);

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct CatalogHarness {
    id: CatalogId,
    name: CatalogName,
    /// None for snapshots from a host that cannot inspect its harnesses.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    available: Option<bool>,
    #[schema(max_items = 72)]
    provider_ids: Vec<CatalogId>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum CatalogStatus {
    Discovered,
    SignInRequired,
    ConsentRequired,
    Limited,
    Unavailable,
    External,
    Manual,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct CatalogProvider {
    id: CatalogId,
    name: CatalogName,
    #[serde(deserialize_with = "crate::model::string_enum")]
    status: CatalogStatus,
    /// Only a discovered provider can list models.
    #[schema(max_items = 256)]
    #[serde(deserialize_with = "crate::model::objects")]
    models: Vec<CatalogModel>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct CatalogModel {
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")]
    id: String,
    name: CatalogName,
    is_default: bool,
    /// Null when the provider did not report a default effort.
    #[schema(required = true)]
    #[serde(deserialize_with = "Option::deserialize")]
    default_effort: Option<CatalogEffort>,
    #[schema(max_items = 16)]
    efforts: Vec<CatalogEffort>,
}

#[derive(Default, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Catalog {
    /// Present only for the operator who can manage this host's connection.
    #[schema(nullable = false, read_only)]
    #[serde(
        default,
        deserialize_with = "crate::model::reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    pub managed: Option<bool>,
    /// Only approved addresses are exposed to the configured endpoint owner.
    #[schema(nullable = false, read_only, max_items = 8)]
    #[serde(
        default,
        deserialize_with = "crate::model::reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    pub profiles: Option<Vec<crate::compatible::CompatibleProfile>>,
    /// Null only when the host has no catalog configured.
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    observed_at: Option<OffsetDateTime>,
    #[schema(max_items = 65)]
    #[serde(deserialize_with = "crate::model::objects")]
    harnesses: Vec<CatalogHarness>,
    #[schema(max_items = 72)]
    #[serde(deserialize_with = "crate::model::objects")]
    providers: Vec<CatalogProvider>,
}

fn distinct<T: Eq + Hash>(mut values: impl Iterator<Item = T>) -> bool {
    let mut seen = HashSet::new();
    values.all(|value| seen.insert(value))
}

pub(crate) fn token(value: &str, max: usize, punctuation: &[u8]) -> bool {
    (1..=max).contains(&value.len())
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || punctuation.contains(&b))
}

pub(crate) fn valid_model_id(id: &str) -> bool {
    (1..=128).contains(&id.len())
        && id.as_bytes()[0].is_ascii_alphanumeric()
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._/-".contains(&b))
}

pub(crate) fn valid_name(name: &str) -> bool {
    (1..=128).contains(&name.len())
        && name.trim_ascii() == name
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b" +._()-".contains(&b))
}

impl CatalogModel {
    fn valid(&self) -> bool {
        token(&self.id, 64, b"._-")
            && valid_name(&self.name.0)
            && self.efforts.len() <= 16
            && self
                .default_effort
                .as_ref()
                .is_none_or(|effort| self.efforts.contains(effort))
            && distinct(self.efforts.iter())
            && self
                .efforts
                .iter()
                .all(|effort| token(&effort.0, 32, b"_-"))
    }
}

impl CatalogProvider {
    fn valid(&self) -> bool {
        !self.id.0.starts_with("compatible-")
            && valid_name(&self.name.0)
            && (self.models.is_empty() || matches!(self.status, CatalogStatus::Discovered))
            && self.models.len() <= 256
            && distinct(self.models.iter().map(|model| &model.id))
            && self.models.iter().filter(|model| model.is_default).count() <= 1
            && self.models.iter().all(CatalogModel::valid)
    }
}

impl Catalog {
    pub fn add_endpoints(
        &mut self,
        data: crate::compatible::CompatibleCatalog,
    ) -> Result<(), Error> {
        self.profiles = Some(data.profiles);
        if data.endpoints.is_empty() {
            return Ok(());
        }
        // The API schema reserves eight additional providers and one
        // harness so even a full host snapshot remains readable.
        const ACP: &str = "ainigma-acp-v2";
        if !self.harnesses.iter().any(|h| h.id.0 == ACP) {
            self.harnesses.push(CatalogHarness {
                id: CatalogId(ACP.into()),
                name: CatalogName("Ainigma custom harness (ACP v2)".into()),
                available: Some(true),
                provider_ids: vec![],
            });
        }
        let harness = self
            .harnesses
            .iter_mut()
            .find(|h| h.id.0 == ACP)
            .ok_or(Error::Internal)?;
        for endpoint in data.endpoints {
            harness.provider_ids.push(CatalogId(endpoint.id.clone()));
            self.providers.push(CatalogProvider {
                id: CatalogId(endpoint.id),
                name: CatalogName(endpoint.name),
                status: CatalogStatus::Discovered,
                models: endpoint
                    .models
                    .into_iter()
                    .map(|model| CatalogModel {
                        name: CatalogName(model.name),
                        id: model.id,
                        is_default: false,
                        default_effort: None,
                        efforts: model.efforts.into_iter().map(CatalogEffort).collect(),
                    })
                    .collect(),
            });
        }
        self.observed_at.get_or_insert_with(OffsetDateTime::now_utc);
        Ok(())
    }

    pub fn supports(&self, choice: &crate::evaluation::EvaluationConfiguration) -> bool {
        self.harnesses.iter().any(|harness| {
            harness.available != Some(false)
                && harness.id.0 == choice.harness
                && harness
                    .provider_ids
                    .iter()
                    .any(|id| id.0 == choice.provider)
        }) && self.providers.iter().any(|provider| {
            provider.id.0 == choice.provider
                && matches!(provider.status, CatalogStatus::Discovered)
                && provider.models.iter().any(|model| {
                    model.id == choice.model
                        && choice.effort.as_ref().is_none_or(|level| {
                            model.efforts.iter().any(|effort| &effort.0 == level)
                        })
                })
        })
    }

    fn valid_snapshot(&self) -> bool {
        if self.observed_at.is_none() || self.harnesses.len() > 64 || self.providers.len() > 64 {
            return false;
        }
        let providers: HashSet<_> = self.providers.iter().map(|provider| &provider.id).collect();
        providers.len() == self.providers.len()
            && self.providers.iter().all(CatalogProvider::valid)
            && distinct(self.harnesses.iter().map(|harness| &harness.id))
            && self.harnesses.iter().all(|harness| {
                valid_name(&harness.name.0)
                    && distinct(harness.provider_ids.iter())
                    && harness.provider_ids.iter().all(|id| providers.contains(id))
            })
    }

    fn read(path: &Path) -> Result<Self, Error> {
        if !path.is_absolute() {
            return Err(Error::Unavailable);
        }
        let parent = path.parent().ok_or(Error::Unavailable)?;
        let name = path.file_name().ok_or(Error::Unavailable)?;
        let directory = files::directory(parent).map_err(|_| Error::Unavailable)?;
        let mut remaining = MAX_BYTES;
        let bytes =
            files::read(&directory, name, &mut remaining).map_err(|_| Error::Unavailable)?;
        let JsonObject(snapshot): JsonObject<Self> =
            serde_json::from_slice(&bytes).map_err(|_| Error::Unavailable)?;
        if !snapshot.valid_snapshot() {
            return Err(Error::Unavailable);
        }
        Ok(snapshot)
    }

    pub async fn load(path: Option<PathBuf>) -> Result<Self, Error> {
        let Some(path) = path else {
            return Ok(Self::default());
        };
        // A blocking read can outlive the HTTP deadline or a disconnected
        // client. Hold capacity until the worker itself finishes.
        static READS: Semaphore = Semaphore::const_new(4);
        let permit = READS.try_acquire().map_err(|_| Error::Unavailable)?;
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            Self::read(&path)
        })
        .await
        .map_err(|_| Error::Unavailable)?
    }
}
