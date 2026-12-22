//! The API owns plan discovery. Deployments with an external catalog can
//! instead supply a validated, read-only snapshot of their harnesses.
use std::{
    collections::HashSet,
    hash::Hash,
    path::{Path, PathBuf},
    sync::LazyLock,
};

use serde::{Deserialize, Serialize};
use time::OffsetDateTime;
use tokio::sync::Semaphore;
use utoipa::ToSchema;

use crate::{
    error::Error,
    files,
    model::JsonObject,
    plan,
    subscription::{AccessError, Subscription},
    tool_calling::ToolCallingMode,
};

const MAX_BYTES: u64 = 128 * 1024 - 1;

#[derive(Clone, Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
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

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[schema(pattern = "^[a-zA-Z0-9+._()/~-](?:[a-zA-Z0-9 +._()/:~-]{0,126}[a-zA-Z0-9+._()/-])?$")]
struct CatalogName(String);

#[derive(Clone, Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[schema(pattern = "^[a-z0-9][a-z0-9_-]{0,31}$")]
struct CatalogEffort(String);

#[derive(Clone, Deserialize, Serialize, ToSchema)]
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

#[derive(Clone, Deserialize, Serialize, ToSchema)]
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

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct CatalogProvider {
    id: CatalogId,
    name: CatalogName,
    #[serde(deserialize_with = "crate::model::string_enum")]
    status: CatalogStatus,
    /// Only a discovered provider can list models.
    #[schema(max_items = 2048)]
    #[serde(deserialize_with = "crate::model::objects")]
    models: Vec<CatalogModel>,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct CatalogModel {
    #[schema(schema_with = model_id_schema)]
    id: String,
    name: CatalogName,
    is_default: bool,
    /// Null when the provider did not report a default effort.
    #[schema(required = true)]
    #[serde(deserialize_with = "Option::deserialize")]
    default_effort: Option<CatalogEffort>,
    #[schema(max_items = 16)]
    efforts: Vec<CatalogEffort>,
    /// Tool-calling protocols this model can use with an evaluation harness.
    #[schema(max_items = 8)]
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    tool_calling: Vec<ToolCallingMode>,
    /// Operator-configured generation settings for compatible models.
    #[schema(nullable = false, read_only)]
    #[serde(
        default,
        deserialize_with = "crate::model::reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    defaults: Option<crate::compatible::ModelDefaults>,
}

#[derive(Clone, Default, Deserialize, Serialize, ToSchema)]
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

// A rolling alias (~) or a variant (:free, :batch, ...) is part of the
// exact model identity. Never strip it or resolve it to another model.
const MODEL_ID: &str = "^~?[A-Za-z0-9][A-Za-z0-9._/-]*(?::[A-Za-z0-9][A-Za-z0-9._-]*)*$";
const MODEL_ID_LIMIT: usize = 128;

pub(crate) fn model_id_schema() -> utoipa::openapi::schema::Object {
    use utoipa::openapi::schema::{ObjectBuilder, Type};
    ObjectBuilder::new()
        .schema_type(Type::String)
        .pattern(Some(MODEL_ID))
        .max_length(Some(MODEL_ID_LIMIT))
        .build()
}

pub(crate) fn valid_model_id(id: &str) -> bool {
    static PATTERN: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(MODEL_ID).unwrap());
    id.len() <= MODEL_ID_LIMIT && PATTERN.is_match(id)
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
            && self.tool_calling.len() <= 8
            && distinct(self.tool_calling.iter())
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

const ACP: &str = "ainigma-acp-v2";
const ACP_NAME: &str = "Ainigma custom harness (ACP v2)";

fn acp_available() -> bool {
    std::env::var("RANGE_ACP_HARNESS_AVAILABLE").is_ok_and(|value| value == "1")
}

fn acp_ready(path: &Path) -> bool {
    path.is_absolute() && path.symlink_metadata().is_ok_and(|meta| meta.is_file())
}

fn codex_available() -> bool {
    // The trusted runner can be on the host while the API is in a container.
    if let Ok(value) = std::env::var("RANGE_CODEX_AVAILABLE") {
        return value == "1";
    }
    let path = std::env::var_os("PATH").unwrap_or_default();
    std::env::split_paths(&path)
        .filter(|dir| dir.is_absolute())
        .take(128)
        .any(|dir| {
            let path = dir.join("codex");
            path.is_file() && rustix::fs::access(&path, rustix::fs::Access::EXEC_OK).is_ok()
        })
}

impl Catalog {
    // Provider discovery is cached. A colocated runner can restart separately,
    // so apply its current readiness to the response and admission check.
    pub fn check_runner(&mut self, file: &Path) {
        if let Some(harness) = self.harnesses.iter_mut().find(|h| h.id.0 == ACP) {
            harness.available = Some(acp_ready(file));
        }
    }

    pub async fn discover(subscription: &Subscription) -> (u64, Self) {
        use CatalogStatus::*;
        let (version, grant) = subscription.versioned_access().await;
        let (status, models) = match grant {
            Ok(access) => match plan::models(&access).await {
                Ok(models) => (Discovered, models),
                Err(plan::Error::Throttled) => (Limited, vec![]),
                Err(_) => (Unavailable, vec![]),
            },
            Err(AccessError::SignInRequired) => (SignInRequired, vec![]),
            Err(AccessError::ConsentRequired) => (ConsentRequired, vec![]),
            Err(AccessError::Limited) => (Limited, vec![]),
            Err(AccessError::Unavailable) => (Unavailable, vec![]),
        };
        (
            version,
            Self::subscription(status, models, codex_available(), acp_available()),
        )
    }

    fn subscription(
        status: CatalogStatus,
        models: Vec<plan::Model>,
        codex: bool,
        acp: bool,
    ) -> Self {
        let provider = CatalogProvider {
            id: CatalogId("chatgpt".into()),
            name: CatalogName("ChatGPT subscription".into()),
            status,
            models: models
                .into_iter()
                .map(|model| CatalogModel {
                    id: model.id,
                    name: CatalogName(model.name),
                    is_default: model.is_default,
                    default_effort: model.default_effort.map(CatalogEffort),
                    efforts: model.efforts.into_iter().map(CatalogEffort).collect(),
                    tool_calling: vec![ToolCallingMode::OpenAiChat],
                    defaults: None,
                })
                .collect(),
        };
        let mut catalog = Self {
            observed_at: Some(OffsetDateTime::now_utc()),
            managed: Some(true),
            profiles: None,
            harnesses: [(ACP, ACP_NAME, acp), ("codex", "Codex", codex)]
                .into_iter()
                .map(|(id, name, available)| CatalogHarness {
                    id: CatalogId(id.into()),
                    name: CatalogName(name.into()),
                    available: Some(available),
                    provider_ids: vec![provider.id.clone()],
                })
                .collect(),
            providers: vec![provider],
        };
        if !catalog.valid_snapshot()
            || !serde_json::to_vec(&catalog).is_ok_and(|bytes| bytes.len() as u64 <= MAX_BYTES)
        {
            catalog.providers[0].status = CatalogStatus::Unavailable;
            catalog.providers[0].models.clear();
        }
        catalog
    }

    pub fn has_model(&self, provider: &str, model: &str) -> bool {
        self.providers.iter().any(|entry| {
            entry.id.0 == provider
                && matches!(entry.status, CatalogStatus::Discovered)
                && entry.models.iter().any(|m| m.id == model)
        })
    }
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
        if !self.harnesses.iter().any(|h| h.id.0 == ACP) {
            self.harnesses.push(CatalogHarness {
                id: CatalogId(ACP.into()),
                name: CatalogName(ACP_NAME.into()),
                available: None,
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
                        default_effort: model.defaults.reasoning_effort.clone().map(CatalogEffort),
                        defaults: Some(model.defaults),
                        efforts: model.efforts.into_iter().map(CatalogEffort).collect(),
                        tool_calling: vec![ToolCallingMode::OpenAiChat],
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
                        && model.tool_calling.contains(&choice.tool_calling)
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runner_readiness_requires_a_live_regular_file() {
        let directory = tempfile::tempdir().unwrap();
        let marker = directory.path().join("ready");
        assert!(!acp_ready(directory.path()));
        assert!(!acp_ready(&marker));
        std::fs::write(&marker, []).unwrap();
        assert!(acp_ready(&marker));
        std::fs::remove_file(&marker).unwrap();
        assert!(!acp_ready(&marker));
        std::os::unix::fs::symlink("/dev/null", &marker).unwrap();
        assert!(!acp_ready(&marker));
    }

    #[test]
    fn managed_harness_availability_reflects_host_probe_results() {
        let catalog = Catalog::subscription(CatalogStatus::Discovered, Vec::new(), false, true);
        let value = serde_json::to_value(catalog).unwrap();
        let harnesses = value["harnesses"].as_array().unwrap();
        let availability = |id: &str| {
            harnesses.iter().find(|entry| entry["id"] == id).unwrap()["available"]
                .as_bool()
                .unwrap()
        };
        assert!(availability("ainigma-acp-v2"));
        assert!(!availability("codex"));
    }

    #[test]
    fn subscription_models_advertise_tool_calling_for_evaluations() {
        let catalog = Catalog::subscription(
            CatalogStatus::Discovered,
            vec![plan::Model {
                id: "fixture-model".into(),
                name: "Fixture Model".into(),
                is_default: true,
                default_effort: Some("low".into()),
                efforts: vec!["low".into()],
            }],
            true,
            true,
        );
        let value = serde_json::to_value(catalog).unwrap();
        assert_eq!(value["providers"][0]["id"], "chatgpt");
        assert_eq!(
            value["providers"][0]["models"][0]["tool_calling"],
            serde_json::json!(["openai_chat"])
        );
    }
}
