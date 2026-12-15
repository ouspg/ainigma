//! The supervisor receives a typed intent, optional console section and independent catalog IDs.
use std::{collections::HashMap, path::Path, sync::LazyLock};

use serde::{Deserialize, Deserializer, Serialize};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    catalog::{CatalogId, token, valid_model_id},
    compatible, connection,
    error::Error,
    model::JsonObject,
};

// Allow up to 12 JSON bytes per Unicode scalar, including escaped surrogate pairs.
const MAX_REPLY: u64 = 24 * 1024;

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChatCommand {
    #[serde(deserialize_with = "request_id")]
    #[schema(pattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")]
    request_id: Uuid,
    provider: CatalogId,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")]
    model: String,
    #[serde(deserialize_with = "crate::model::string_enum")]
    intent: ChatIntent,
    /// Optional console section for static guidance. Never include a route or record ID.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_view",
        skip_serializing_if = "Option::is_none"
    )]
    view: Option<ChatView>,
}

fn request_id<'de, D: Deserializer<'de>>(d: D) -> Result<Uuid, D::Error> {
    let value = String::deserialize(d)?;
    Uuid::try_parse(&value)
        .ok()
        .filter(|id| id.to_string() == value)
        .ok_or_else(|| serde::de::Error::custom("expected a canonical UUID"))
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum ChatView {
    Overview,
    Catalog,
    Evaluations,
    Publish,
    Agents,
    Run,
    Standings,
}

fn present_view<'de, D: Deserializer<'de>>(d: D) -> Result<Option<ChatView>, D::Error> {
    crate::model::string_enum(d).map(Some)
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum ChatIntent {
    HelpNavigation,
    HelpOverview,
    HelpCatalog,
    HelpEvaluations,
    HelpReleases,
    HelpAgents,
    HelpRun,
    HelpStandings,
    HelpModels,
    HelpHarnesses,
    HelpEffort,
    HelpUsage,
    HelpCache,
    HelpConnect,
    OptionsModels,
    OptionsHarnesses,
    OptionsEfforts,
    ChooseModel,
    ChooseHarness,
    ChooseEffort,
    NavigateCatalog,
    NavigateEvaluations,
    NavigateOverview,
    NavigateReleases,
    NavigateAgents,
    NavigateRun,
    NavigateStandings,
}

#[derive(Deserialize, Serialize, ToSchema, PartialEq)]
#[serde(rename_all = "snake_case")]
enum ChatTool {
    Help,
    Options,
    Choose,
    Navigate,
}

impl ChatIntent {
    fn tool(&self) -> ChatTool {
        match self {
            Self::HelpNavigation
            | Self::HelpOverview
            | Self::HelpCatalog
            | Self::HelpEvaluations
            | Self::HelpReleases
            | Self::HelpAgents
            | Self::HelpRun
            | Self::HelpStandings
            | Self::HelpModels
            | Self::HelpHarnesses
            | Self::HelpEffort
            | Self::HelpUsage
            | Self::HelpCache
            | Self::HelpConnect => ChatTool::Help,
            Self::OptionsModels | Self::OptionsHarnesses | Self::OptionsEfforts => {
                ChatTool::Options
            }
            Self::ChooseModel | Self::ChooseHarness | Self::ChooseEffort => ChatTool::Choose,
            Self::NavigateCatalog
            | Self::NavigateEvaluations
            | Self::NavigateOverview
            | Self::NavigateReleases
            | Self::NavigateAgents
            | Self::NavigateRun
            | Self::NavigateStandings => ChatTool::Navigate,
        }
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChatResult {
    #[schema(min_length = 1, max_length = 1800)]
    text: String,
    #[serde(deserialize_with = "crate::model::string_enum")]
    tool: ChatTool,
}

impl ChatCommand {
    pub fn compatible_model(&self) -> Result<bool, Error> {
        let endpoint = self.provider.0.starts_with("compatible-");
        if !(if endpoint {
            valid_model_id(&self.model)
        } else {
            token(&self.model, 64, b"._-")
        }) {
            return Err(Error::InvalidInput);
        }
        Ok(endpoint)
    }

    pub async fn compatible_reply(
        self,
        service: &compatible::Service,
        owner: Uuid,
    ) -> Result<ChatResult, Error> {
        // Only a fixed guide entry leaves the host. The server derives the
        // permitted tool independently of any text the provider returns.
        static GUIDE: LazyLock<HashMap<String, String>> = LazyLock::new(|| {
            serde_json::from_str(include_str!(
                "../../../cyber-range/client/src/chat-guide.json"
            ))
            .expect("invalid operator chat guide")
        });
        let key = serde_json::to_value(&self.intent).map_err(|_| Error::Internal)?;
        let guidance = key
            .as_str()
            .and_then(|id| GUIDE.get(id))
            .ok_or(Error::Internal)?;
        let prompt = format!(
            "Help an Ainigma operator. Paraphrase only this guidance in one or two short sentences of plain text. Never claim access to live data or that an action has happened.\n{guidance}"
        );
        let _turn = service.begin_chat(owner, self.request_id)?;
        let response = service
            .complete(owner, &self.provider.0, &self.model, &prompt, None)
            .await?;
        self.validate(ChatResult {
            text: response.text,
            tool: self.intent.tool(),
        })
    }

    pub async fn execute(self, socket: &Path) -> Result<ChatResult, Error> {
        let mut line = serde_json::to_string(&self).map_err(|_| Error::Internal)?;
        line.push('\n');
        let reply = connection::exchange(socket, &line, MAX_REPLY).await?;
        match reply.as_str() {
            "limited" => return Err(Error::Throttled),
            "error" => return Err(Error::Unavailable),
            _ => {}
        }
        let JsonObject(result): JsonObject<ChatResult> =
            serde_json::from_str(&reply).map_err(|_| Error::Unavailable)?;
        self.validate(result)
    }

    fn validate(&self, result: ChatResult) -> Result<ChatResult, Error> {
        if result.tool != self.intent.tool()
            || result
                .text
                .chars()
                .any(|c| c.is_control() && !matches!(c, '\n' | '\t'))
            || result.text.trim().is_empty()
            || result.text.chars().count() > 1800
        {
            return Err(Error::Unavailable);
        }
        Ok(result)
    }
}
