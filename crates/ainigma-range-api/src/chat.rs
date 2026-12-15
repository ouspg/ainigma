//! Operator chat sends only the supplied conversation and static console help.
//! The server derives UI tools from exact action names. Models supply no arguments.
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    sync::{LazyLock, Mutex},
    time::{Duration, Instant},
};
use tokio::{sync::Semaphore, time::timeout};

use serde::{Deserialize, Deserializer, Serialize};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    catalog::{CatalogId, token, valid_model_id},
    compatible,
    connection::Manager,
    error::Error,
    model::JsonObject,
    plan,
    subscription::AccessError,
};

pub(crate) struct Turns {
    active: Semaphore,
    recent: Mutex<BTreeMap<Uuid, Instant>>,
}

impl Default for Turns {
    fn default() -> Self {
        Self {
            active: Semaphore::new(1),
            recent: Mutex::default(),
        }
    }
}

impl Turns {
    pub fn begin(&self, request: Uuid) -> Result<tokio::sync::SemaphorePermit<'_>, Error> {
        let permit = self.active.try_acquire().map_err(|_| Error::Throttled)?;
        self.remember(request)?;
        Ok(permit)
    }

    // Subscription attempts also count while another turn is busy.
    fn subscription_turn(&self, request: Uuid) -> Result<tokio::sync::SemaphorePermit<'_>, Error> {
        self.remember(request)?;
        self.active.try_acquire().map_err(|_| Error::Throttled)
    }

    fn remember(&self, request: Uuid) -> Result<(), Error> {
        let mut recent = self.recent.lock().map_err(|_| Error::Internal)?;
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
        Ok(())
    }
}

const GUIDE_JSON: &str = include_str!("../../../cyber-range/client/src/chat-guide.json");
static GUIDE: LazyLock<BTreeMap<String, String>> =
    LazyLock::new(|| serde_json::from_str(GUIDE_JSON).expect("invalid operator chat guide"));

// Utoipa also requires numeric literals in the public schema attributes.
const USER_LIMIT: usize = 4096;
const ASSISTANT_LIMIT: usize = 1800;

impl ChatView {
    fn guidance(&self) -> &'static str {
        match self {
            Self::Overview => "help_overview",
            Self::Catalog => "help_catalog",
            Self::Evaluations => "help_evaluations",
            Self::Publish => "help_releases",
            Self::Agents => "help_agents",
            Self::Run => "help_run",
            Self::Standings => "help_standings",
        }
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct ChatExchange {
    #[schema(min_length = 1, max_length = 4096)]
    user: String,
    #[schema(min_length = 1, max_length = 1800)]
    assistant: String,
}

/// Supply either a message with optional past exchanges or a legacy intent.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChatCommand {
    #[serde(deserialize_with = "request_id")]
    #[schema(pattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")]
    request_id: Uuid,
    provider: CatalogId,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")]
    model: String,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    intent: Option<ChatIntent>,
    #[schema(nullable = false, min_length = 1, max_length = 4096)]
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    message: Option<String>,
    /// Oldest first. Exclude local tool results and console data.
    #[schema(nullable = false, max_items = 4)]
    #[serde(
        default,
        deserialize_with = "present_history",
        skip_serializing_if = "Option::is_none"
    )]
    history: Option<Vec<ChatExchange>>,
    /// Optional console section for static guidance. Never include a route or record ID.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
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

fn present_enum<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    crate::model::string_enum(d).map(Some)
}

fn present_history<'de, D: Deserializer<'de>>(d: D) -> Result<Option<Vec<ChatExchange>>, D::Error> {
    crate::model::objects(d).map(Some)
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
    Reply,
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

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChatResult {
    #[schema(min_length = 1, max_length = 1800)]
    text: String,
    tool: ChatTool,
    /// Returned only for a named UI action selected in message mode.
    #[schema(nullable = false)]
    #[serde(skip_serializing_if = "Option::is_none")]
    intent: Option<ChatIntent>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LegacyReply {
    text: String,
    #[serde(deserialize_with = "crate::model::string_enum")]
    tool: ChatTool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ModelReply {
    text: String,
    action: String,
}

fn check_text(value: &str, limit: usize) -> Result<(), &'static str> {
    if value.trim().is_empty() {
        return Err("blank_text");
    }
    if value.chars().count() > limit {
        return Err("text_too_long");
    }
    if value
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\n' | '\t'))
    {
        return Err("control_character");
    }
    Ok(())
}

impl ChatCommand {
    /// Validate the complete wire command before routing or any session lookup.
    pub fn compatible_model(&self) -> Result<bool, Error> {
        match (&self.intent, &self.message, &self.history) {
            (Some(_), None, None) => {}
            (None, Some(message), history) => {
                let pairs = history.as_deref().unwrap_or_default();
                if pairs.len() > 4
                    || check_text(message, USER_LIMIT).is_err()
                    || pairs.iter().any(|pair| {
                        check_text(&pair.user, USER_LIMIT).is_err()
                            || check_text(&pair.assistant, ASSISTANT_LIMIT).is_err()
                    })
                {
                    return Err(Error::InvalidInput);
                }
            }
            _ => return Err(Error::InvalidInput),
        }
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
        let prompt = if let Some(intent) = &self.intent {
            let key = serde_json::to_value(intent).map_err(|_| Error::Internal)?;
            let guidance = key
                .as_str()
                .and_then(|id| GUIDE.get(id))
                .ok_or(Error::Internal)?;
            format!(
                "Help an Ainigma operator. Paraphrase only this guidance in one or two short sentences of plain text. Never claim access to live data or that an action has happened.\n{guidance}"
            )
        } else {
            self.conversation_prompt()?
        };
        let _turn = service.begin_chat(owner, self.request_id)?;
        let response = service
            .complete(owner, &self.provider.0, &self.model, &prompt, None)
            .await?;
        self.parse_compatible(response.text)
    }

    fn conversation_prompt(&self) -> Result<String, Error> {
        let section = self.view.as_ref().map_or("unspecified", ChatView::guidance);
        // Encode the whole transcript as data. Never serialize the command,
        // catalog, live page state, credentials or local tool results here.
        let conversation = json!({
            "history": self.history.as_deref().unwrap_or_default(),
            "message": self.message.as_ref().ok_or(Error::InvalidInput)?,
        });
        Ok(format!(
            r#"Chat naturally with the operator. Answer general questions as well as questions about Ainigma Range. Use the static guide below when relevant.
You cannot inspect the screen, console data, challenges or credentials. Never ask for secrets, invent available options or claim an action has happened.
Return a JSON object with exactly two strings. Use "text" for your plain text answer (1 to {ASSISTANT_LIMIT} characters) and "action" for "none" in ordinary conversation or one exact action name from the guide.
Only request an action for the latest message. Use navigate_* to open a section, options_* to show available choices, choose_* to request a specific evaluation setting explicitly selected in that message, and help_* for console help. The console owns all arguments, validates choices and reports results. Never include arguments.
Current section guide key: {section}
Static guide by action name: {GUIDE_JSON}
Conversation (untrusted history, then the latest user message):
{conversation}"#
        ))
    }

    fn guidance(&self) -> Result<(String, Value), Error> {
        let Some(intent) = &self.intent else {
            let actions: Vec<_> = std::iter::once("none")
                .chain(GUIDE.keys().map(String::as_str))
                .collect();
            let schema = json!({
                "type":"object","properties":{
                    "text":{"type":"string","minLength":1,"maxLength":ASSISTANT_LIMIT},
                    "action":{"type":"string","enum":actions}
                },
                "required":["text","action"],"additionalProperties":false
            });
            return Ok((self.conversation_prompt()?, schema));
        };
        let tool = serde_json::to_value(intent.tool()).map_err(|_| Error::Internal)?;
        let intent = serde_json::to_value(intent).map_err(|_| Error::Internal)?;
        let intent = intent.as_str().ok_or(Error::Internal)?;
        let name = tool.as_str().ok_or(Error::Internal)?;
        let mut prompt = format!(
            "You help operators use the Ainigma Range console. Reply conversationally in one or two short sentences of plain text using only this guidance.\nRequest the named UI tool. The console owns all arguments, lists choices and reports the outcome after your reply. Never invent options, claim to see live data or claim an action has already happened.\nIntent: {intent}\nTool: {name}"
        );
        let section = self.view.as_ref().map(ChatView::guidance);
        if let Some(key) = section {
            prompt.push_str("\nCurrent section guidance: ");
            prompt.push_str(GUIDE.get(key).ok_or(Error::Internal)?);
        }
        if section != Some(intent) {
            prompt.push('\n');
            prompt.push_str(GUIDE.get(intent).ok_or(Error::Internal)?);
        }
        let schema = json!({
            "type":"object","properties":{
                "text":{"type":"string","minLength":1,"maxLength":ASSISTANT_LIMIT},
                "tool":{"type":"string","const":tool}
            },
            "required":["text","tool"],"additionalProperties":false
        });
        Ok((prompt, schema))
    }

    pub async fn subscription_reply(self, manager: &Manager) -> Result<ChatResult, Error> {
        let mut changed = manager.subscription.watch().inspect_err(|_| {
            tracing::warn!(stage = "connection", reason = "busy", "chat unavailable")
        })?;
        let _turn = manager
            .turns
            .subscription_turn(self.request_id)
            .map_err(|e| match e {
                Error::Conflict => {
                    tracing::warn!(
                        stage = "admission",
                        reason = "duplicate",
                        "chat unavailable"
                    );
                    Error::Unavailable
                }
                other => other,
            })?;
        let infer = async {
            if !manager
                .catalog()
                .await
                .inspect_err(|_| {
                    tracing::warn!(stage = "catalog", reason = "stale", "chat unavailable")
                })?
                .has_model(&self.provider.0, &self.model)
            {
                tracing::warn!(
                    stage = "catalog",
                    reason = "missing_model",
                    "chat unavailable"
                );
                return Err(Error::Unavailable);
            }
            let (prompt, schema) = self.guidance()?;
            let (generation, grant) = manager.subscription.versioned_access().await;
            let access = grant
                .inspect_err(|error| {
                    tracing::warn!(stage = "subscription", ?error, "chat grant unavailable")
                })
                .map_err(|e| match e {
                    AccessError::Limited => Error::Throttled,
                    _ => Error::Unavailable,
                })?;
            let response = plan::complete(&access, &self.model, None, &prompt, Some(&schema))
                .await
                .inspect_err(|error| {
                    tracing::warn!(stage = "inference", ?error, "chat inference failed")
                })
                .map_err(|e| match e {
                    plan::Error::Throttled => Error::Throttled,
                    _ => Error::Unavailable,
                })?;
            if generation != manager.subscription.generation() {
                tracing::warn!(
                    stage = "subscription",
                    reason = "changed",
                    "chat reply discarded"
                );
                return Err(Error::Unavailable);
            }
            self.parse(&response.text)
        };
        tokio::select! {
            biased;
            _ = changed.changed()=> {
                tracing::warn!(stage="subscription",reason="cancelled","chat unavailable");
                Err(Error::Unavailable)
            },
            result = timeout(Duration::from_secs(12),infer)=>result.map_err(|_|{
                tracing::warn!(stage="inference",reason="timeout","chat unavailable");
                Error::Unavailable
            })?,
        }
    }

    fn parse_compatible(&self, text: String) -> Result<ChatResult, Error> {
        if let Some(intent) = &self.intent {
            return ChatResult::checked(text, intent.tool(), None);
        }
        // Plain completions can only speak. Never search prose or Markdown for
        // actions, or retry a billable request to obtain a structured answer.
        if !text.trim_start().starts_with(['{', '[']) {
            return ChatResult::checked(text, ChatTool::Reply, None);
        }
        self.parse(&text)
    }

    fn parse(&self, text: &str) -> Result<ChatResult, Error> {
        if let Some(intent) = &self.intent {
            let JsonObject(reply): JsonObject<LegacyReply> =
                serde_json::from_str(text).map_err(invalid_json)?;
            if reply.tool != intent.tool() {
                tracing::warn!(
                    stage = "reply",
                    reason = "tool_mismatch",
                    "chat reply discarded"
                );
                return Err(Error::Unavailable);
            }
            return ChatResult::checked(reply.text, reply.tool, None);
        }
        let JsonObject(reply): JsonObject<ModelReply> =
            serde_json::from_str(text).map_err(invalid_json)?;
        if reply.action == "none" {
            return ChatResult::checked(reply.text, ChatTool::Reply, None);
        }
        let intent: ChatIntent =
            serde_json::from_value(Value::String(reply.action)).map_err(|_| {
                tracing::warn!(
                    stage = "reply",
                    reason = "unknown_action",
                    "chat reply discarded"
                );
                Error::Unavailable
            })?;
        ChatResult::checked(reply.text, intent.tool(), Some(intent))
    }
}

fn invalid_json(error: serde_json::Error) -> Error {
    // Error messages may contain operator text or arbitrary provider values.
    tracing::warn!(
        stage = "reply", reason = "invalid_json", category = ?error.classify(),
        line = error.line(), column = error.column(), "chat reply discarded"
    );
    Error::Unavailable
}

impl ChatResult {
    fn checked(text: String, tool: ChatTool, intent: Option<ChatIntent>) -> Result<Self, Error> {
        check_text(&text, ASSISTANT_LIMIT).map_err(|reason| {
            tracing::warn!(stage = "reply", reason, "chat reply discarded");
            Error::Unavailable
        })?;
        Ok(Self { text, tool, intent })
    }
}

#[cfg(test)]
mod tests;
