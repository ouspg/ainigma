//! Operator-managed provider connections and bounded SDK calls.
mod provider;
mod settings;
#[cfg(test)]
mod settings_tests;

use std::{
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
    time::Duration,
};

use serde::{Deserialize, Serialize};
use sqlx::{PgPool, types::Json};
use tokio::{sync::Semaphore, time::timeout};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::tool_calling::{
    InferenceMessage, InferenceTool, MAX_INFERENCE_MESSAGES, MAX_INFERENCE_TOOLS, ToolCallingMode,
};
use crate::{
    catalog::{token, valid_model_id, valid_name},
    error::Error,
    model::{JsonObject, present, present_object},
    vault::private_connection,
};
use provider::Authorized;
pub use provider::{Completion, OperatorProviderFailure, ProviderDiagnostic, ProviderFailure};
pub(crate) use provider::{ProviderError, ReplyError};
pub use settings::{ConnectionSettings, ModelDefaults};

const MAX_MODELS: usize = 2048;
// Settings consume the endpoint's separate 512 KiB persistence budget.
const MAX_CONFIGURED_MODELS: usize = 256;

fn default_base() -> String {
    async_openai::config::OPENAI_API_BASE.to_owned()
}

#[derive(Deserialize, ToSchema)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum CompatibleCommand {
    Create {
        profile: String,
        name: String,
        /// Defaults to the OpenAI SDK base URL, https://api.openai.com/v1.
        #[serde(default = "default_base")]
        #[schema(max_length = 512)]
        base_url: String,
        #[serde(default, deserialize_with = "present")]
        #[schema(nullable = false, write_only, max_length = 4096)]
        api_key: Option<String>,
        #[serde(default, deserialize_with = "settings::connection")]
        connection: ConnectionSettings,
        #[serde(default, deserialize_with = "settings::headers")]
        #[schema(write_only)]
        headers: BTreeMap<String, String>,
    },
    ConfigureEndpoint {
        profile: String,
        /// Revision seen when the editor opened. Stale edits return a conflict.
        #[serde(default, deserialize_with = "present")]
        #[schema(nullable = false)]
        expected_revision: Option<Uuid>,
        name: String,
        /// Omit to keep existing connection settings. An empty object resets them.
        #[serde(default, deserialize_with = "present_object")]
        #[schema(nullable = false)]
        connection: Option<ConnectionSettings>,
        /// Preserve omitted headers, set strings and remove null entries.
        #[serde(default, deserialize_with = "settings::headers")]
        #[schema(write_only)]
        headers: BTreeMap<String, Option<String>>,
    },
    Rotate {
        profile: String,
        #[serde(default, deserialize_with = "present")]
        #[schema(nullable = false, write_only, max_length = 4096)]
        api_key: Option<String>,
    },
    Refresh {
        profile: String,
    },
    ConfigureModel {
        profile: String,
        /// Revision seen when the editor opened. Stale edits return a conflict.
        #[serde(default, deserialize_with = "present")]
        #[schema(nullable = false)]
        expected_revision: Option<Uuid>,
        #[schema(schema_with = crate::catalog::model_id_schema)]
        model: String,
        #[schema(max_items = 16)]
        efforts: Vec<String>,
        /// Omit to keep existing defaults. An empty object resets them.
        #[serde(default, deserialize_with = "present_object")]
        #[schema(nullable = false)]
        defaults: Option<ModelDefaults>,
    },
    Remove {
        profile: String,
    },
}

#[derive(Clone, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleCatalog {
    #[schema(max_items = 8)]
    pub profiles: Vec<CompatibleProfile>,
    #[schema(max_items = 8)]
    pub endpoints: Vec<CompatibleEndpoint>,
}

#[derive(Clone, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleProfile {
    #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
    pub id: String,
    #[schema(required = false, read_only)]
    pub revision: Uuid,
    #[schema(max_length = 512)]
    pub base_url: String,
    #[schema(required = false)]
    pub connection: ConnectionSettings,
    #[schema(required = false, max_items = 16)]
    pub header_names: Vec<String>,
}

#[derive(Clone, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleEndpoint {
    #[schema(pattern = "^compatible-[a-z0-9][a-z0-9._-]{0,31}$")]
    pub id: String,
    #[schema(pattern = "^[a-zA-Z0-9+._()-](?:[a-zA-Z0-9 +._()-]{0,126}[a-zA-Z0-9+._()-])?$")]
    pub name: String,
    #[schema(pattern = "^[a-z0-9][a-z0-9._-]{0,31}$")]
    pub profile: String,
    #[schema(max_items = 2048)]
    pub models: Vec<CompatibleModel>,
}

#[derive(Clone, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CompatibleModel {
    #[schema(schema_with = crate::catalog::model_id_schema)]
    pub id: String,
    #[schema(schema_with = crate::catalog::model_id_schema)]
    pub name: String,
    #[schema(max_items = 16)]
    pub efforts: Vec<String>,
    #[schema(required = false)]
    pub defaults: ModelDefaults,
}

#[derive(Clone)]
pub struct Service(Arc<Host>);

struct Host {
    db: PgPool,
    allow_dev_endpoints: bool,
    requests: Semaphore,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    profile: String,
    name: String,
    base_url: String,
    models: Vec<String>,
    efforts: BTreeMap<String, Vec<String>>,
    #[serde(
        default,
        deserialize_with = "settings::connection",
        skip_serializing_if = "ConnectionSettings::is_empty"
    )]
    connection: ConnectionSettings,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    header_names: Vec<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    model_defaults: BTreeMap<String, ModelDefaults>,
    #[serde(skip_serializing)]
    revision: Uuid,
}

impl Entry {
    fn for_edit(existing: Option<&Self>, expected_revision: Option<Uuid>) -> Result<Self, Error> {
        if expected_revision
            .is_some_and(|expected| existing.is_none_or(|entry| entry.revision != expected))
        {
            return Err(Error::Conflict);
        }
        existing.cloned().ok_or(Error::NotFound)
    }

    fn provider(&self) -> String {
        format!("compatible-{}", self.profile)
    }

    fn efforts(&self, model: &str) -> &[String] {
        self.efforts.get(model).map_or(&[], Vec::as_slice)
    }

    fn valid(&self) -> bool {
        token(&self.profile, 32, b"._-")
            && valid_name(&self.name)
            && self.connection.valid()
            && self.header_names.len() <= 16
            && self.header_names.is_sorted_by(|a, b| a < b)
            && self
                .header_names
                .iter()
                .all(|name| settings::valid_header_name(name))
            && provider::valid_models(&self.models)
            && self.efforts.len() <= MAX_CONFIGURED_MODELS
            && self.efforts.iter().all(|(id, values)| {
                let mut seen = BTreeSet::new();
                valid_model_id(id)
                    && values.len() <= 16
                    && values.iter().all(|v| token(v, 32, b"_-") && seen.insert(v))
            })
            && self.model_defaults.len() <= MAX_CONFIGURED_MODELS
            && self
                .model_defaults
                .iter()
                .all(|(id, defaults)| valid_model_id(id) && defaults.valid(self.efforts(id)))
    }

    fn configure_model(
        &mut self,
        model: String,
        efforts: Vec<String>,
        defaults: Option<ModelDefaults>,
    ) -> Result<(), Error> {
        if !self.models.contains(&model) {
            return Err(Error::InvalidInput);
        }
        if let Some(defaults) = defaults {
            if defaults == ModelDefaults::default() {
                self.model_defaults.remove(&model);
            } else {
                self.model_defaults.insert(model.clone(), defaults);
            }
        }
        if efforts.is_empty() {
            self.efforts.remove(&model);
        } else {
            self.efforts.insert(model, efforts);
        }
        // Keep settings across temporary discovery gaps. Only reclaim space
        // for an active model when a settings map would exceed its quota.
        if self.efforts.len() > MAX_CONFIGURED_MODELS
            || self.model_defaults.len() > MAX_CONFIGURED_MODELS
        {
            let active: BTreeSet<_> = self.models.iter().collect();
            self.efforts.retain(|id, _| active.contains(id));
            self.model_defaults.retain(|id, _| active.contains(id));
        }
        self.valid().then_some(()).ok_or(Error::InvalidInput)
    }
}

#[derive(Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
struct Credential {
    base_url: String,
    // An explicitly keyless endpoint still needs a complete Vault envelope.
    #[serde(deserialize_with = "Option::deserialize")]
    api_key: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    headers: BTreeMap<String, String>,
}

impl Credential {
    fn decode(raw: &str, entry: &Entry) -> Result<Self, Error> {
        let JsonObject(stored): JsonObject<Self> =
            serde_json::from_str(raw).map_err(|_| Error::Unavailable)?;
        if stored.base_url != entry.base_url || !stored.headers.keys().eq(entry.header_names.iter())
        {
            return Err(Error::Unavailable);
        }
        stored.validate().map_err(|_| Error::Unavailable)?;
        Ok(stored)
    }

    fn patch_headers(&mut self, headers: BTreeMap<String, Option<String>>) -> Result<(), Error> {
        // A single patch can replace all sixteen names with sixteen new ones.
        if headers.len() > 32 {
            return Err(Error::InvalidInput);
        }
        for (name, value) in headers {
            if let Some(value) = value {
                self.headers.insert(name, value);
            } else {
                self.headers.remove(&name);
            }
        }
        Ok(())
    }

    fn validate(&self) -> Result<(), Error> {
        if let Some(key) = &self.api_key {
            provider::validate_key(key)?;
        }
        settings::validate_headers(&self.headers)
    }

    fn encode(&self) -> Result<String, Error> {
        self.validate()?;
        let secret = serde_json::to_string(self).map_err(|_| Error::Internal)?;
        // JSON escaping can increase the size beyond the Vault envelope bound.
        if secret.len() > 16 * 1024 {
            return Err(Error::InvalidInput);
        }
        Ok(secret)
    }
}

impl Host {
    async fn entries(&self, owner: Uuid) -> Result<Vec<Entry>, Error> {
        timeout(Duration::from_secs(3), async {
            let Json(entries): Json<Vec<Entry>> =
                sqlx::query_scalar("select private.range_compatible_list($1)")
                    .bind(owner)
                    .fetch_one(&self.db)
                    .await
                    .map_err(Error::from)?;
            if entries.len() > 8 || !entries.iter().all(Entry::valid) {
                return Err(Error::Unavailable);
            }
            Ok(entries)
        })
        .await
        .map_err(|_| Error::Unavailable)?
    }

    async fn credential(&self, owner: Uuid, entry: &Entry) -> Result<Credential, Error> {
        timeout(Duration::from_secs(4), async {
            let mut conn = private_connection(&self.db).await?;
            // Both STABLE functions see the same statement snapshot. Never
            // pair an older model/tenant selection with rotated credentials.
            let raw = sqlx::query_scalar::<_, Option<String>>(
                "select case when exists (
                    select from jsonb_array_elements(private.range_compatible_list($1)) as endpoint
                    where endpoint->>'profile' = $2 and (endpoint->>'revision')::uuid = $3
                ) then private.range_provider_read($1, $4) end",
            )
            .bind(owner)
            .bind(&entry.profile)
            .bind(entry.revision)
            .bind(entry.provider())
            .fetch_one(&mut *conn)
            .await
            .map_err(|_| Error::Unavailable)?
            .ok_or(Error::Unavailable)?;
            Credential::decode(&raw, entry)
        })
        .await
        .map_err(|_| Error::Unavailable)?
    }

    async fn discover(&self, entry: &mut Entry, credential: &Credential) -> Result<(), Error> {
        let _slot = self.requests.try_acquire().map_err(|_| Error::Throttled)?;
        entry.models = Authorized::new(&entry.connection, credential, self.allow_dev_endpoints)?
            .discover()
            .await?;
        Ok(())
    }

    async fn connect(
        &self,
        session: &str,
        mut entry: Entry,
        expected: Option<Uuid>,
        credential: Credential,
    ) -> Result<(), Error> {
        let secret = credential.encode()?;
        entry.header_names = credential.headers.keys().cloned().collect();
        if entry.base_url != credential.base_url || !entry.valid() {
            return Err(Error::InvalidInput);
        }
        self.discover(&mut entry, &credential).await?;
        self.save(session, &entry, expected, Some(secret)).await
    }

    async fn save(
        &self,
        session: &str,
        entry: &Entry,
        expected: Option<Uuid>,
        secret: Option<String>,
    ) -> Result<(), Error> {
        let saved = timeout(Duration::from_secs(3), async {
            let mut conn = private_connection(&self.db).await?;
            // Resolve the still-live session in the same statement as the write.
            sqlx::query_scalar::<_, bool>(
                "select private.range_compatible_save(
                    (private.range_session($1, '{}'::jsonb)->>'user_id')::uuid,$2,$3,$4)",
            )
            .bind(session)
            .bind(Json(entry))
            .bind(secret)
            .bind(expected)
            .fetch_one(&mut *conn)
            .await
            .map_err(Error::from)
        })
        .await
        .map_err(|_| Error::Unavailable)??;
        if !saved {
            return Err(Error::Conflict);
        }
        Ok(())
    }

    async fn remove(&self, session: &str, entry: &Entry) -> Result<(), Error> {
        let removed = timeout(Duration::from_secs(3), async {
            let mut conn = private_connection(&self.db).await?;
            sqlx::query_scalar::<_, bool>(
                "select private.range_compatible_remove(
                    (private.range_session($1, '{}'::jsonb)->>'user_id')::uuid,$2,$3)",
            )
            .bind(session)
            .bind(&entry.profile)
            .bind(entry.revision)
            .fetch_one(&mut *conn)
            .await
            .map_err(Error::from)
        })
        .await
        .map_err(|_| Error::Unavailable)??;
        if !removed {
            return Err(Error::Conflict);
        }
        Ok(())
    }
}

fn catalog(entries: Vec<Entry>) -> CompatibleCatalog {
    CompatibleCatalog {
        profiles: entries
            .iter()
            .map(|entry| CompatibleProfile {
                id: entry.profile.clone(),
                revision: entry.revision,
                base_url: entry.base_url.clone(),
                connection: entry.connection.clone(),
                header_names: entry.header_names.clone(),
            })
            .collect(),
        endpoints: entries
            .into_iter()
            .map(|entry| CompatibleEndpoint {
                id: entry.provider(),
                name: entry.name,
                profile: entry.profile,
                models: entry
                    .models
                    .into_iter()
                    .map(|id| CompatibleModel {
                        efforts: entry.efforts.get(&id).cloned().unwrap_or_default(),
                        defaults: entry.model_defaults.get(&id).cloned().unwrap_or_default(),
                        name: id.clone(),
                        id,
                    })
                    .collect(),
            })
            .collect(),
    }
}

impl Service {
    pub fn new(db: PgPool, allow_dev_endpoints: bool) -> Self {
        Self(Arc::new(Host {
            db,
            allow_dev_endpoints,
            requests: Semaphore::new(4),
        }))
    }

    pub async fn list(&self, user: Uuid) -> Result<CompatibleCatalog, Error> {
        self.0.entries(user).await.map(catalog)
    }

    pub async fn apply(
        &self,
        user: Uuid,
        session: &str,
        command: CompatibleCommand,
    ) -> Result<CompatibleCatalog, Error> {
        let host = &self.0;
        let profile = match &command {
            CompatibleCommand::Create { profile, .. }
            | CompatibleCommand::ConfigureEndpoint { profile, .. }
            | CompatibleCommand::Rotate { profile, .. }
            | CompatibleCommand::Refresh { profile }
            | CompatibleCommand::ConfigureModel { profile, .. }
            | CompatibleCommand::Remove { profile } => profile,
        };
        if !token(profile, 32, b"._-") {
            return Err(Error::InvalidInput);
        }
        let entries = host.entries(user).await?;
        let existing = entries.iter().find(|entry| entry.profile == *profile);
        match command {
            CompatibleCommand::Create {
                profile,
                name,
                base_url,
                api_key,
                connection,
                headers,
            } => {
                let base_url = base_url.trim().trim_end_matches('/').to_owned();
                let credential = Credential {
                    base_url: base_url.clone(),
                    api_key,
                    headers,
                };
                if let Some(entry) = existing {
                    if entry.name != name
                        || entry.base_url != base_url
                        || entry.connection != connection
                        || host.credential(user, entry).await? != credential
                    {
                        return Err(Error::Conflict);
                    }
                    return Ok(catalog(entries));
                }
                if entries.len() >= 8 {
                    return Err(Error::Conflict);
                }
                let entry = Entry {
                    profile,
                    name,
                    base_url,
                    models: Vec::new(),
                    efforts: BTreeMap::new(),
                    connection,
                    header_names: Vec::new(),
                    model_defaults: BTreeMap::new(),
                    revision: Uuid::nil(),
                };
                host.connect(session, entry, None, credential).await?;
            }
            CompatibleCommand::ConfigureEndpoint {
                name,
                expected_revision,
                connection,
                headers,
                ..
            } => {
                let mut entry = Entry::for_edit(existing, expected_revision)?;
                let mut credential = host.credential(user, &entry).await?;
                let expected = entry.revision;
                entry.name = name;
                if let Some(connection) = connection {
                    entry.connection = connection;
                }
                credential.patch_headers(headers)?;
                host.connect(session, entry, Some(expected), credential)
                    .await?;
            }
            CompatibleCommand::Rotate { api_key, .. } => {
                let entry = existing.ok_or(Error::NotFound)?;
                let mut credential = host.credential(user, entry).await?;
                credential.api_key = api_key;
                host.connect(session, entry.clone(), Some(entry.revision), credential)
                    .await?;
            }
            CompatibleCommand::Refresh { .. } => {
                let mut entry = existing.cloned().ok_or(Error::NotFound)?;
                let credential = host.credential(user, &entry).await?;
                host.discover(&mut entry, &credential).await?;
                host.save(session, &entry, Some(entry.revision), None)
                    .await?;
            }
            CompatibleCommand::ConfigureModel {
                model,
                expected_revision,
                efforts,
                defaults,
                ..
            } => {
                let mut entry = Entry::for_edit(existing, expected_revision)?;
                entry.configure_model(model, efforts, defaults)?;
                host.save(session, &entry, Some(entry.revision), None)
                    .await?;
            }
            CompatibleCommand::Remove { .. } => {
                if let Some(entry) = existing {
                    host.remove(session, entry).await?;
                }
            }
        }
        host.entries(user).await.map(catalog)
    }

    pub async fn complete(
        &self,
        user: Uuid,
        provider: &str,
        model: &str,
        prompt: &str,
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let host = &self.0;
        let id = provider
            .strip_prefix("compatible-")
            .ok_or(Error::InvalidInput)?;
        if prompt.len() > 32768 || prompt.trim().is_empty() {
            return Err(Error::InvalidInput);
        }
        let _slot = host.requests.try_acquire().map_err(|_| Error::Throttled)?;
        let entry = host
            .entries(user)
            .await?
            .into_iter()
            .find(|entry| entry.profile == id && entry.models.iter().any(|m| m == model))
            .ok_or(Error::NotFound)?;
        if effort.is_some_and(|value| !entry.efforts(model).iter().any(|e| e == value)) {
            return Err(Error::InvalidInput);
        }
        let credential = host.credential(user, &entry).await?;
        let fallback = ModelDefaults::default();
        let defaults = entry.model_defaults.get(model).unwrap_or(&fallback);
        Authorized::new(&entry.connection, &credential, host.allow_dev_endpoints)?
            .complete(model, prompt, defaults, effort)
            .await
    }

    /// One structured tool-capable completion. Messages and MCP-style tool
    /// definitions come only from the runner-owned private inference channel.
    #[allow(clippy::too_many_arguments)]
    pub async fn complete_chat(
        &self,
        user: Uuid,
        provider: &str,
        mode: ToolCallingMode,
        model: &str,
        messages: &[InferenceMessage],
        tools: &[InferenceTool],
        effort: Option<&str>,
    ) -> Result<Completion, Error> {
        let host = &self.0;
        let id = provider
            .strip_prefix("compatible-")
            .ok_or(Error::InvalidInput)?;
        if messages.is_empty()
            || messages.len() > MAX_INFERENCE_MESSAGES
            || tools.len() > MAX_INFERENCE_TOOLS
        {
            return Err(Error::InvalidInput);
        }
        let _slot = host.requests.try_acquire().map_err(|_| Error::Throttled)?;
        let entry = host
            .entries(user)
            .await?
            .into_iter()
            .find(|entry| entry.profile == id && entry.models.iter().any(|m| m == model))
            .ok_or(Error::NotFound)?;
        if effort.is_some_and(|value| !entry.efforts(model).iter().any(|e| e == value)) {
            return Err(Error::InvalidInput);
        }
        let credential = host.credential(user, &entry).await?;
        let fallback = ModelDefaults::default();
        let defaults = entry.model_defaults.get(model).unwrap_or(&fallback);
        Authorized::new(&entry.connection, &credential, host.allow_dev_endpoints)?
            .complete_chat(mode, model, messages, tools, defaults, effort)
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tool_calling::InferenceRole;

    fn service_without_slots() -> Service {
        let db = PgPool::connect_lazy("postgres://127.0.0.1:1/range").unwrap();
        Service(Arc::new(Host {
            db,
            allow_dev_endpoints: false,
            requests: Semaphore::new(0),
        }))
    }

    fn user_message() -> InferenceMessage {
        InferenceMessage {
            role: InferenceRole::User,
            content: Some("ping".into()),
            thinking: None,
            reasoning_items: None,
            tool_calls: None,
            tool_call_id: None,
        }
    }

    #[tokio::test]
    async fn complete_chat_accepts_up_to_max_inference_messages() {
        let service = service_without_slots();
        for count in [65, 68, MAX_INFERENCE_MESSAGES] {
            let messages = vec![user_message(); count];
            let result = service
                .complete_chat(
                    Uuid::new_v4(),
                    "compatible-test",
                    ToolCallingMode::OpenAiChat,
                    "model",
                    &messages,
                    &[],
                    None,
                )
                .await;
            assert!(
                matches!(result, Err(Error::Throttled)),
                "expected {count} messages to pass count validation"
            );
        }
        let oversized = vec![user_message(); MAX_INFERENCE_MESSAGES + 1];
        let result = service
            .complete_chat(
                Uuid::new_v4(),
                "compatible-test",
                ToolCallingMode::OpenAiChat,
                "model",
                &oversized,
                &[],
                None,
            )
            .await;
        assert!(matches!(result, Err(Error::InvalidInput)));
    }
}
