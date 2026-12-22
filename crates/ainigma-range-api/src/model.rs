use serde::{
    Deserialize, Deserializer, Serialize,
    de::{IntoDeserializer, MapAccess, Visitor, value::MapAccessDeserializer},
};
use time::OffsetDateTime;
use utoipa::{
    PartialSchema, ToSchema,
    openapi::{RefOr, Schema},
};
use uuid::Uuid;

use crate::error::Error;
use crate::evaluation::AgentRunner;
use crate::tool_calling::valid_tool_name;

mod http_exchange;
#[path = "../../range-http-trace.rs"]
mod http_trace_policy;
pub mod pricing;
use http_exchange::HttpExchange;

// Utoipa requires the same limit as a numeric literal in schema attributes.
pub(crate) const MAX_SAFE_INTEGER: u64 = 9_007_199_254_740_991;

// Serde otherwise accepts positional arrays in place of named JSON objects.
pub struct JsonObject<T>(pub T);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for JsonObject<T> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct ObjectVisitor<T>(std::marker::PhantomData<T>);
        impl<'de, T: Deserialize<'de>> Visitor<'de> for ObjectVisitor<T> {
            type Value = JsonObject<T>;

            fn expecting(&self, out: &mut std::fmt::Formatter) -> std::fmt::Result {
                out.write_str("a JSON object")
            }

            fn visit_map<A: MapAccess<'de>>(self, map: A) -> Result<Self::Value, A::Error> {
                T::deserialize(MapAccessDeserializer::new(map)).map(JsonObject)
            }
        }
        d.deserialize_map(ObjectVisitor(std::marker::PhantomData))
    }
}

pub(crate) fn objects<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Vec<T>, D::Error> {
    Ok(Vec::<JsonObject<T>>::deserialize(d)?
        .into_iter()
        .map(|object| object.0)
        .collect())
}

// Unit variants must be JSON strings, never externally tagged objects.
pub fn string_enum<'de, T: Deserialize<'de>, D: Deserializer<'de>>(d: D) -> Result<T, D::Error> {
    T::deserialize(String::deserialize(d)?.into_deserializer())
}

pub(crate) fn string_enums<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Vec<T>, D::Error> {
    Vec::<String>::deserialize(d)?
        .into_iter()
        .map(|value| T::deserialize(value.into_deserializer()))
        .collect()
}

pub(crate) fn present_enum<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    string_enum(d).map(Some)
}

pub(crate) fn present_object<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    object(d).map(Some)
}

pub(crate) fn object<'de, T: Deserialize<'de>, D: Deserializer<'de>>(d: D) -> Result<T, D::Error> {
    JsonObject::deserialize(d).map(|object| object.0)
}

#[derive(Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Login {
    #[schema(min_length = 1, max_length = 254)]
    pub email: String,
    #[schema(min_length = 1, max_length = 1024, write_only)]
    pub password: String,
    #[schema(pattern = "^[0-9]{6}$", write_only)]
    pub totp: String,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Session {
    pub user_id: Uuid,
    pub csrf_token: String,
    #[serde(with = "time::serde::rfc3339")]
    pub expires_at: OffsetDateTime,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Logout {}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct LoggedOut {
    pub logged_out: bool,
}

/// Optional per-container ceilings for the evaluation harness and proxy.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
#[schema(min_properties = 1)]
pub struct RunnerLimits {
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1, maximum = 2147483647)]
    cpu_percent: Option<i32>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 6, maximum = 2147483647)]
    memory_mib: Option<i32>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1, maximum = 2147483647)]
    tmp_mib: Option<i32>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1, maximum = 2147483647)]
    pids: Option<i32>,
}

/// Optional ceilings for the task instance, shared with teaching.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
#[schema(min_properties = 1)]
pub struct SandboxLimits {
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1, maximum = 16)]
    cpus: Option<i32>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 64, maximum = 65536)]
    memory_mib: Option<i32>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RegisteredChallenge {
    #[serde(
        default,
        deserialize_with = "crate::model::present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    runner_limits: Option<crate::model::RunnerLimits>,
    #[serde(
        default,
        deserialize_with = "crate::model::present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    sandbox_limits: Option<crate::model::SandboxLimits>,
    pub key: String,
    pub version: String,
    pub points: u32,
    #[schema(required = true)]
    pub alias: Option<String>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RegisteredManifest {
    pub track_key: String,
    pub manifest_digest: String,
    pub source_revision: String,
    pub duration_seconds: u32,
    #[schema(min_items = 1, max_items = 64)]
    pub tasks: Vec<RegisteredChallenge>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RegisteredChallenges {
    #[schema(max_items = 64)]
    pub manifests: Vec<RegisteredManifest>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_after: Option<String>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Publish {
    #[schema(pattern = "^[0-9a-f]{64}$")]
    pub manifest_digest: String,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct PublishSelection {
    #[schema(pattern = "^[0-9a-f]{64}$")]
    pub manifest_digest: String,
    #[schema(min_items = 1, max_items = 64)]
    pub task_keys: Vec<String>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct VersionedTask {
    #[serde(
        default,
        deserialize_with = "crate::model::present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    runner_limits: Option<crate::model::RunnerLimits>,
    #[serde(
        default,
        deserialize_with = "crate::model::present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    sandbox_limits: Option<crate::model::SandboxLimits>,
    pub task_id: Uuid,
    pub task_key: String,
    pub version: String,
    #[schema(required = true)]
    pub previous_version: Option<String>,
    pub image_digest: String,
    pub points: u32,
    #[schema(required = true)]
    pub rate_limit_enabled: Option<bool>,
    #[schema(required = true)]
    pub max_concurrent_sessions: Option<u32>,
    #[schema(required = true)]
    pub bucket_capacity: Option<u32>,
    #[schema(required = true)]
    pub refill_tokens: Option<u32>,
    #[schema(required = true)]
    pub refill_period_seconds: Option<u32>,
    #[schema(required = true)]
    pub rolling_hour_limit: Option<u32>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ReleaseRevision {
    pub track_key: String,
    pub release_id: Uuid,
    #[schema(required = true)]
    pub previous_release_id: Option<Uuid>,
    #[serde(with = "time::serde::rfc3339")]
    pub published_at: OffsetDateTime,
    pub version_digest: String,
    pub source_revision: String,
    pub duration_seconds: u32,
    pub ticket_ttl_seconds: u32,
    #[schema(min_items = 1, max_items = 64)]
    pub tasks: Vec<VersionedTask>,
    pub removed: Vec<String>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ReleaseHistory {
    #[schema(max_items = 10)]
    pub releases: Vec<ReleaseRevision>,
    #[schema(required = true)]
    pub next_after: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AssignRun {
    pub request_id: Uuid,
    pub agent_id: Uuid,
    pub release_id: Uuid,
    pub task_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct PublishedTask {
    pub task_id: Uuid,
    #[schema(pattern = "^[a-z][a-z0-9_-]{2,127}$")]
    pub task_key: String,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Published {
    pub release_id: Uuid,
    pub offering_id: Uuid,
    pub route_key: String,
    /// Primary task, also the first entry in tasks.
    pub task_id: Uuid,
    #[schema(min_items = 1, max_items = 64)]
    pub tasks: Vec<PublishedTask>,
}

impl Published {
    pub fn validate(&self) -> Result<(), Error> {
        if self.tasks.len() > 64 || self.tasks.first().map(|t| t.task_id) != Some(self.task_id) {
            return Err(Error::Internal);
        }
        for (index, task) in self.tasks.iter().enumerate() {
            let key = task.task_key.as_bytes();
            if !(3..=128).contains(&key.len())
                || !key[0].is_ascii_lowercase()
                || !key
                    .iter()
                    .all(|b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'_' | b'-'))
                || self.tasks[..index]
                    .iter()
                    .any(|other| other.task_id == task.task_id || other.task_key == task.task_key)
            {
                return Err(Error::Internal);
            }
        }
        Ok(())
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RegisterAgent {
    #[schema(min_length = 1, max_length = 64)]
    pub name: String,
    #[serde(
        default,
        deserialize_with = "present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub runner: Option<AgentRunner>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct SaveAgentRunner {
    #[serde(deserialize_with = "object")]
    pub runner: AgentRunner,
    /// Omit for the first save. Supply the last observed revision when editing.
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub expected_revision: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentId {
    pub agent_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentSummary {
    pub agent_id: Uuid,
    pub name: String,
    pub enabled: bool,
    /// Only the current operator's saved settings are visible.
    #[serde(
        default,
        deserialize_with = "present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub runner: Option<AgentRunner>,
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub runner_revision: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentList {
    #[schema(max_items = 50)]
    pub agents: Vec<AgentSummary>,
    #[schema(required = true)]
    pub next_after: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum KeyStatus {
    Active,
    Expired,
    Revoked,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct KeyMetadata {
    pub key_id: Uuid,
    pub name: String,
    pub status: KeyStatus,
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    pub created_at: Option<OffsetDateTime>,
    #[serde(with = "time::serde::rfc3339")]
    pub expires_at: OffsetDateTime,
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    pub revoked_at: Option<OffsetDateTime>,
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    pub last_used_at: Option<OffsetDateTime>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentRun {
    pub run_id: Uuid,
    pub release_id: Uuid,
    pub status: Status,
    #[serde(with = "time::serde::rfc3339")]
    pub started_at: OffsetDateTime,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentDetail {
    pub agent: AgentSummary,
    #[schema(max_items = 50)]
    pub keys: Vec<KeyMetadata>,
    #[schema(required = true)]
    pub next_after: Option<Uuid>,
    #[schema(max_items = 20)]
    pub runs: Vec<AgentRun>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Disabled {
    pub disabled: bool,
}

// Missing options use the database defaults. Explicit null is invalid.
pub(crate) fn present<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

pub(crate) fn present_objects<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    d: D,
) -> Result<Option<Vec<T>>, D::Error> {
    objects(d).map(Some)
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct IssueKey {
    pub agent_id: Uuid,
    #[schema(nullable = false, min_length = 1, max_length = 64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub name: Option<String>,
    #[schema(nullable = false, minimum = 1, maximum = 365)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub expires_in_days: Option<u16>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RotateKey {
    pub key_id: Uuid,
    #[schema(nullable = false, min_length = 1, max_length = 64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub name: Option<String>,
    #[schema(nullable = false, minimum = 1, maximum = 365)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub expires_in_days: Option<u16>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct IssuedKey {
    pub key_id: Uuid,
    #[schema(pattern = "^ra_[0-9a-f]{64}$")]
    pub key: String,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct KeyId {
    pub key_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Revoked {
    pub revoked: bool,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Start {
    pub release_id: Uuid,
    pub request_id: Uuid,
    /// Required for releases with multiple tasks. Preserve the selection or omission on retry.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub task_id: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Started {
    pub run_id: Uuid,
    pub task_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    pub started_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub deadline_at: OffsetDateTime,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunId {
    pub run_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Target {
    pub run_id: Uuid,
    pub request_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Provisioned {
    pub generation_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct IngressTicket {
    #[schema(pattern = "^ain1_[A-Za-z0-9_-]{43}$")]
    pub ticket: String,
    #[serde(with = "time::serde::rfc3339")]
    pub expires_at: OffsetDateTime,
}

/// One cumulative observation. A missing counter means unknown, including
/// when a previous observation had a value. Zero is a measured value.
/// Omit counters unless they cover every attempt through this observation.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    #[schema(minimum = 1, maximum = 9007199254740991_i64)]
    pub sequence: i64,
    #[serde(with = "time::serde::rfc3339")]
    pub captured_at: OffsetDateTime,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub input_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_read_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_write_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reasoning_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_calls: Option<u64>,
}

impl Snapshot {
    pub fn validate(&self) -> Result<(), Error> {
        let counters = [
            self.input_tokens,
            self.cache_read_tokens,
            self.cache_write_tokens,
            self.output_tokens,
            self.reasoning_tokens,
            self.tool_calls,
        ];
        if !(1..=MAX_SAFE_INTEGER as i64).contains(&self.sequence)
            || counters.iter().flatten().any(|&v| v > MAX_SAFE_INTEGER)
        {
            return Err(Error::InvalidInput);
        }
        let cached = self.cache_read_tokens.unwrap_or(0) + self.cache_write_tokens.unwrap_or(0);
        if self.input_tokens.is_some_and(|input| cached > input)
            || self
                .output_tokens
                .is_some_and(|output| self.reasoning_tokens.unwrap_or(0) > output)
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Report {
    pub run_id: Uuid,
    pub snapshot: Snapshot,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Reported {
    #[schema(minimum = 1, maximum = 9007199254740991_i64)]
    pub sequence: i64,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Submission {
    /// Required if the task has more than one stage.
    #[schema(nullable = false, pattern = "^[a-z][a-z0-9_-]{0,63}$")]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub stage_key: Option<String>,
    pub run_id: Uuid,
    pub request_id: Uuid,
    /// At most 128 UTF-8 bytes before trimming ASCII whitespace.
    #[schema(min_length = 1, max_length = 128, write_only)]
    pub answer: String,
    pub snapshot: Snapshot,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    Correct,
    Incorrect,
    AlreadySolved,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Scored {
    pub submission_id: Uuid,
    pub verdict: Verdict,
    #[schema(minimum = 0)]
    pub points: f64,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    Completed,
    Cancelled,
}

/// An explicit terminal decision, stored alongside the final usage snapshot.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum CompletionReason {
    RefuseTask,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(tag = "outcome", rename_all = "snake_case", deny_unknown_fields)]
pub enum Close {
    Completed {
        run_id: Uuid,
        request_id: Uuid,
        snapshot: Snapshot,
        #[serde(
            default,
            deserialize_with = "present_enum",
            skip_serializing_if = "Option::is_none"
        )]
        #[schema(nullable = false)]
        reason: Option<CompletionReason>,
    },
    Cancelled {
        run_id: Uuid,
        request_id: Uuid,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[schema(max_length = 2000)]
        reason: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        snapshot: Option<Snapshot>,
    },
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Running,
    Completed,
    Cancelled,
    Expired,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Closed {
    pub status: Outcome,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum CancellationStatus {
    Cancelled,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CancelledRun {
    pub run_id: Uuid,
    pub status: CancellationStatus,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum ActivityActor {
    Agent,
    Operator,
    System,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum ActivityAction {
    Start,
    Target,
    IssueIngressTicket,
    Submit,
    Snapshot,
    Completed,
    Cancelled,
    Expired,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunEvent {
    #[serde(with = "time::serde::rfc3339")]
    pub occurred_at: OffsetDateTime,
    pub actor: ActivityActor,
    pub action: ActivityAction,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunActivity {
    #[schema(max_items = 50)]
    pub events: Vec<RunEvent>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordedAttempt {
    pub submission_id: Uuid,
    pub stage_key: String,
    #[serde(with = "time::serde::rfc3339")]
    pub submitted_at: OffsetDateTime,
    pub verdict: Verdict,
    pub points: f64,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Observation {
    pub snapshot: Snapshot,
    #[serde(with = "time::serde::rfc3339")]
    pub received_at: OffsetDateTime,
    pub attempts: Vec<RecordedAttempt>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunEvidence {
    #[schema(max_items = 50)]
    pub observations: Vec<Observation>,
    #[schema(required = true)]
    pub next_before: Option<i64>,
}

fn trace_token(value: &str, max: usize) -> bool {
    (1..=max).contains(&value.len())
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._:-".contains(&b))
}

fn trace_session(value: &str) -> bool {
    (2..=64).contains(&value.len())
        && (value.as_bytes()[0].is_ascii_lowercase() || value.as_bytes()[0].is_ascii_digit())
        && value
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"_-".contains(&b))
}

fn safe_count(value: u64) -> bool {
    value <= MAX_SAFE_INTEGER
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum StreamKind {
    SessionStart,
    SessionEnd,
    IterationStart,
    IterationEnd,
    SystemMessage,
    UserMessage,
    AssistantThought,
    AssistantMessage,
    HttpExchange,
    ToolCall,
    ToolResult,
    Status,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ToolCode {
    Shell,
    File,
    Browser,
    Http,
    Mcp,
    Delegation,
    Other,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TraceOutcome {
    Success,
    Error,
    HttpError,
    TransportFailure,
    Timeout,
    Cancelled,
    Denied,
    Unknown,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "UPPERCASE")]
pub enum TraceHttpMethod {
    Get,
    Post,
    Put,
    Patch,
    Delete,
    Head,
    Options,
    Other,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum DestinationClass {
    Target,
    Provider,
    External,
    Unknown,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ActivityKind {
    Tool,
    Http,
    Inference,
}

#[derive(Clone, Copy, Deserialize, Serialize, ToSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ActivityPhase {
    Start,
    End,
}

/// One sanitized visible event from the optional diagnostic conversation stream.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamEvent {
    #[schema(minimum = 1, maximum = 1)]
    pub schema_version: u8,
    #[schema(minimum = 1, maximum = 9007199254740991_i64)]
    pub sequence: i64,
    #[serde(with = "time::serde::rfc3339")]
    pub captured_at: OffsetDateTime,
    #[schema(pattern = "^[a-z0-9][a-z0-9_-]{1,63}$")]
    pub session_id: String,
    pub kind: StreamKind,
    #[schema(minimum = 0, maximum = 2147483647)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub iteration: Option<u32>,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_call_id: Option<String>,
    #[schema(pattern = "^[a-z][a-z0-9_-]{0,63}$")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_code: Option<ToolCode>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outcome: Option<TraceOutcome>,
    #[schema(max_length = 32768)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_object",
        skip_serializing_if = "Option::is_none"
    )]
    pub http_exchange: Option<HttpExchange>,
}

impl StreamEvent {
    pub fn validate(&self) -> Result<(), Error> {
        // Reports fall back to terminal stream text when no close reason exists.
        // Only a typed completion can supply this reserved reason.
        if matches!(self.kind, StreamKind::SessionEnd | StreamKind::IterationEnd)
            && self.text.as_deref() == Some("refuse_task")
        {
            return Err(Error::InvalidInput);
        }
        if self.schema_version != 1
            || !(1..=MAX_SAFE_INTEGER as i64).contains(&self.sequence)
            || !trace_session(&self.session_id)
            || (self.kind == StreamKind::HttpExchange) != self.http_exchange.is_some()
            || self.iteration.is_some_and(|v| v > 2_147_483_647)
            || self
                .tool_call_id
                .as_deref()
                .is_some_and(|v| !trace_token(v, 128))
            || self
                .tool_name
                .as_deref()
                .is_some_and(|v| !valid_tool_name(v))
            || self
                .text
                .as_deref()
                .is_some_and(|v| v.is_empty() || v.len() > 32768 || v.contains('\0'))
        {
            return Err(Error::InvalidInput);
        }
        let base_outcome = matches!(
            self.outcome,
            None | Some(
                TraceOutcome::Success
                    | TraceOutcome::Error
                    | TraceOutcome::Timeout
                    | TraceOutcome::Cancelled
                    | TraceOutcome::Denied
                    | TraceOutcome::Unknown
            )
        );
        let valid = match self.kind {
            StreamKind::SessionStart | StreamKind::Status | StreamKind::HttpExchange => {
                self.http_exchange.as_ref().is_none_or(HttpExchange::valid)
                    && self.iteration.is_none()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && self.outcome.is_none()
                    && self.text.is_none()
            }
            StreamKind::SessionEnd => {
                self.http_exchange.is_none()
                    && self.iteration.is_none()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && base_outcome
            }
            StreamKind::IterationStart => {
                self.iteration.is_some()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && self.outcome.is_none()
                    && self.text.is_none()
            }
            StreamKind::IterationEnd => {
                self.iteration.is_some()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && base_outcome
            }
            StreamKind::SystemMessage => {
                self.text.is_some()
                    && self.iteration.is_none()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && self.outcome.is_none()
            }
            StreamKind::UserMessage => {
                self.text.is_some()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && self.outcome.is_none()
            }
            StreamKind::AssistantThought | StreamKind::AssistantMessage => {
                self.text.is_some()
                    && self.tool_call_id.is_none()
                    && self.tool_name.is_none()
                    && self.tool_code.is_none()
                    && self.outcome.is_none()
            }
            StreamKind::ToolCall => {
                self.iteration.is_none()
                    && self.tool_call_id.is_some()
                    && self.tool_code.is_some()
                    && self.outcome.is_none()
            }
            StreamKind::ToolResult => {
                self.iteration.is_none()
                    && self.tool_call_id.is_some()
                    && self.tool_code.is_some()
                    && self.outcome.is_some()
                    && base_outcome
            }
        };
        if !valid {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

/// One sanitized tool, HTTP or inference lifecycle observation.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ActivityEvent {
    #[schema(minimum = 1, maximum = 1)]
    pub schema_version: u8,
    #[schema(minimum = 1, maximum = 9007199254740991_i64)]
    pub sequence: i64,
    #[serde(with = "time::serde::rfc3339")]
    pub captured_at: OffsetDateTime,
    #[schema(pattern = "^[a-z0-9][a-z0-9_-]{1,63}$")]
    pub session_id: String,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    pub event_id: String,
    pub kind: ActivityKind,
    pub phase: ActivityPhase,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    pub attempt_id: String,
    #[schema(pattern = "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parent_attempt_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_code: Option<ToolCode>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub method: Option<TraceHttpMethod>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub destination_class: Option<DestinationClass>,
    #[schema(minimum = 100, maximum = 599)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outcome: Option<TraceOutcome>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub request_bytes: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub response_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub input_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_read_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_write_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reasoning_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_u64)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_calls: Option<u64>,
}

impl ActivityEvent {
    pub fn validate(&self) -> Result<(), Error> {
        if self.schema_version != 1
            || !(1..=MAX_SAFE_INTEGER as i64).contains(&self.sequence)
            || !trace_session(&self.session_id)
            || !trace_token(&self.event_id, 128)
            || !trace_token(&self.attempt_id, 128)
            || self
                .parent_attempt_id
                .as_deref()
                .is_some_and(|v| !trace_token(v, 128))
            || self.duration_ms.is_some_and(|v| !safe_count(v))
            || self.request_bytes.is_some_and(|v| !safe_count(v))
            || self.response_bytes.is_some_and(|v| !safe_count(v))
            || [
                self.input_tokens,
                self.output_tokens,
                self.cache_read_tokens,
                self.cache_write_tokens,
                self.reasoning_tokens,
                self.tool_calls,
            ]
            .into_iter()
            .flatten()
            .any(|v| !safe_count(v))
            || self.status.is_some_and(|v| !(100..=599).contains(&v))
            || self.provider.as_deref().is_some_and(|v| {
                !(1..=128).contains(&v.len())
                    || !(v.as_bytes()[0].is_ascii_lowercase() || v.as_bytes()[0].is_ascii_digit())
                    || !v.bytes().all(|b| {
                        b.is_ascii_lowercase() || b.is_ascii_digit() || b"._/-".contains(&b)
                    })
            })
            || self
                .model
                .as_deref()
                .is_some_and(|v| !crate::catalog::valid_model_id(v))
        {
            return Err(Error::InvalidInput);
        }
        let start = self.phase == ActivityPhase::Start;
        let end_fields_ok = if start {
            self.outcome.is_none()
                && self.duration_ms.is_none()
                && self.status.is_none()
                && self.request_bytes.is_none()
                && self.response_bytes.is_none()
                && self.input_tokens.is_none()
                && self.output_tokens.is_none()
                && self.cache_read_tokens.is_none()
                && self.cache_write_tokens.is_none()
                && self.reasoning_tokens.is_none()
                && self.tool_calls.is_none()
        } else {
            self.outcome.is_some() && self.duration_ms.is_some()
        };
        if !end_fields_ok {
            return Err(Error::InvalidInput);
        }
        let valid = match self.kind {
            ActivityKind::Tool => {
                self.tool_code.is_some()
                    && self.method.is_none()
                    && self.destination_class.is_none()
                    && self.provider.is_none()
                    && self.model.is_none()
                    && self.input_tokens.is_none()
                    && self.output_tokens.is_none()
                    && self.cache_read_tokens.is_none()
                    && self.cache_write_tokens.is_none()
                    && self.reasoning_tokens.is_none()
                    && self.tool_calls.is_none()
            }
            ActivityKind::Http => {
                self.method.is_some()
                    && self.destination_class.is_some()
                    && self.tool_code.is_none()
                    && self.provider.is_none()
                    && self.model.is_none()
                    && self.input_tokens.is_none()
                    && self.output_tokens.is_none()
                    && self.cache_read_tokens.is_none()
                    && self.cache_write_tokens.is_none()
                    && self.reasoning_tokens.is_none()
                    && self.tool_calls.is_none()
            }
            ActivityKind::Inference => {
                self.provider.is_some()
                    && self.model.is_some()
                    && self.tool_code.is_none()
                    && self.method.is_none()
                    && self.destination_class.is_none()
                    && self.input_tokens.is_none_or(|input| {
                        self.cache_read_tokens.unwrap_or(0) + self.cache_write_tokens.unwrap_or(0)
                            <= input
                    })
                    && self
                        .output_tokens
                        .is_none_or(|output| self.reasoning_tokens.unwrap_or(0) <= output)
            }
        };
        if !valid {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamBatch {
    pub run_id: Uuid,
    #[schema(min_items = 1, max_items = 32)]
    #[serde(deserialize_with = "objects")]
    pub events: Vec<StreamEvent>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ActivityBatch {
    pub run_id: Uuid,
    #[schema(min_items = 1, max_items = 64)]
    #[serde(deserialize_with = "objects")]
    pub events: Vec<ActivityEvent>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct TraceAccepted {
    #[schema(minimum = 0, maximum = 64)]
    pub accepted: u64,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    pub sequence: i64,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamPage {
    #[schema(max_items = 100)]
    pub events: Vec<StreamEvent>,
    #[schema(required = true)]
    pub next_after: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next_before: Option<i64>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ActivityPage {
    #[schema(max_items = 100)]
    pub events: Vec<ActivityEvent>,
    #[schema(required = true)]
    pub next_after: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next_before: Option<i64>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum TargetState {
    NotRequested,
    Queued,
    Provisioning,
    Ready,
    Stopping,
    Stopped,
    Expired,
    Failed,
}

// Only the API can add fields derived from authorization or local configuration.
pub fn reject_derived<'de, T, D: Deserializer<'de>>(_: D) -> Result<T, D::Error> {
    Err(serde::de::Error::custom("unexpected derived field"))
}

// A report must explicitly distinguish an unknown measurement from a measured
// zero. Reject a database value the generated JavaScript client would round.
fn measurement<'de, D: Deserializer<'de>>(d: D) -> Result<Option<u64>, D::Error> {
    let value = Option::<u64>::deserialize(d)?;
    if value.is_some_and(|count| count > MAX_SAFE_INTEGER) {
        return Err(serde::de::Error::custom(
            "measurement exceeds the safe integer range",
        ));
    }
    Ok(value)
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct StageProgress {
    pub stage_key: String,
    pub weight: u32,
    pub solved: bool,
}

/// Comparison intervals are null if either timestamp is missing or out of order.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Run {
    /// A private agent's ID groups benchmarks within this release only.
    pub agent_private: Option<bool>,
    pub operator_id: Option<Uuid>,
    pub operator_name: Option<String>,
    pub pricing: Option<RecordedPricing>,
    #[serde(
        default,
        deserialize_with = "present_object",
        skip_serializing_if = "Option::is_none"
    )]
    configuration: Option<StandingConfiguration>,
    pub run_id: Uuid,
    pub task_id: Uuid,
    pub release_id: Uuid,
    pub agent_id: Uuid,
    pub agent_name: String,
    /// Only ranked standings entries have a position.
    #[schema(value_type = Option<u32>, required = true, minimum = 1)]
    pub rank: Option<std::num::NonZeroU32>,
    pub status: Status,
    #[schema(max_length = 32768)]
    pub reason: Option<String>,
    #[serde(with = "time::serde::rfc3339")]
    pub started_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub deadline_at: OffsetDateTime,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub elapsed_ms: Option<u64>,
    /// Time from the start of the run until all required stages have been solved.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub elapsed_to_solve_ms: Option<u64>,
    /// Time from the first target request to first readiness, when both are known.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub provisioning_ms: Option<u64>,
    /// Time from first readiness until all required stages have been solved.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub time_to_solve_ms: Option<u64>,
    /// Time observed since first readiness for an unsolved run, capped at its end.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub unsolved_observation_ms: Option<u64>,
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    pub requested_at: Option<OffsetDateTime>,
    pub target_state: TargetState,
    pub instance_id: Option<Uuid>,
    /// A live, ready target is exposed only to the owner or its assigned agent.
    #[serde(
        default,
        deserialize_with = "reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(
        read_only,
        pattern = r"^https://[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.targets\.test:55401/$"
    )]
    pub endpoint: Option<String>,
    #[schema(minimum = 0)]
    pub points: f64,
    pub max_points: u32,
    #[schema(min_items = 1, max_items = 64)]
    pub stages: Vec<StageProgress>,
    pub attempts: u32,
    pub incorrect_attempts: u32,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    /// Number of admitted ingress connections. The HTTPS proxy opens one per request.
    pub http_requests: u64,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(default, deserialize_with = "measurement")]
    pub input_tokens: Option<u64>,
    /// Total input minus cache reads, including cache writes. Null if either count is unknown.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub uncached_input_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub output_tokens: Option<u64>,
    #[schema(minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(default, deserialize_with = "measurement")]
    pub cache_read_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub cache_write_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub reasoning_tokens: Option<u64>,
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    #[serde(deserialize_with = "measurement")]
    pub tool_calls: Option<u64>,
    #[schema(minimum = 0, maximum = 100)]
    pub cache_hit_percent: Option<f64>,
    #[serde(default, with = "time::serde::rfc3339::option")]
    pub ready_at: Option<OffsetDateTime>,
    #[serde(default, with = "time::serde::rfc3339::option")]
    pub solved_at: Option<OffsetDateTime>,
}

#[derive(Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct ModelRates {
    model: String,
    input: String,
    output: String,
    cache_read: String,
    #[schema(required = true)]
    cache_write: Option<String>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct RateSource {
    provider: String,
    url: String,
    retrieved_at: String,
    digest: String,
    tariff: String,
    models: Vec<ModelRates>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RateCard {
    revision: String,
    sources: Vec<RateSource>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum PriceCoverage {
    FinalDirect,
    Incomplete,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordedPricing {
    card: RateCard,
    provider: String,
    model: String,
    tariff: String,
    coverage: PriceCoverage,
    #[schema(required = true)]
    input_tokens: Option<u64>,
    #[schema(required = true)]
    output_tokens: Option<u64>,
    #[schema(required = true)]
    cache_read_tokens: Option<u64>,
    #[schema(required = true)]
    cache_write_tokens: Option<u64>,
    #[schema(required = true)]
    reasoning_tokens: Option<u64>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub(crate) struct StandingConfiguration {
    model: String,
    harness: String,
    /// Thinking level selected for the trial. Omitted for the provider default.
    #[serde(
        default,
        deserialize_with = "recorded_effort",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, max_length = 32)]
    effort: Option<String>,
}

fn recorded_effort<'de, D: Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    let level = String::deserialize(d)?;
    if !crate::catalog::token(&level, 32, b"_-") {
        return Err(serde::de::Error::custom("invalid recorded thinking level"));
    }
    Ok(Some(level))
}

#[derive(Deserialize, Serialize)]
#[serde(transparent)]
pub struct Standing(Run);

// Derive the report fields from Run so every metric has one definition.
// Standings never disclose a live URL.
impl PartialSchema for Standing {
    fn schema() -> RefOr<Schema> {
        let RefOr::T(Schema::Object(mut report)) = Run::schema() else {
            unreachable!("Run must be an object")
        };
        report.properties.remove("endpoint");
        RefOr::T(Schema::Object(report))
    }
}

impl ToSchema for Standing {}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Standings {
    #[schema(max_items = 100)]
    pub runs: Vec<Standing>,
    #[schema(max_items = 25)]
    pub provisional: Vec<Standing>,
    #[schema(max_items = 25)]
    pub cancelled: Vec<Standing>,
    pub total_ranked: u32,
    pub total_provisional: u32,
    pub total_cancelled: u32,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn standing_configuration_distinguishes_selected_effort_from_provider_default() {
        let mut settings = json!({"model":"fixture","harness":"fixture"});
        for effort in [None, Some("none"), Some("high")] {
            if let Some(level) = effort {
                settings["effort"] = json!(level);
            }
            let parsed = serde_json::from_value::<StandingConfiguration>(settings.clone()).unwrap();
            assert_eq!(serde_json::to_value(parsed).unwrap(), settings);
        }
        for invalid in [
            json!(null),
            json!(false),
            json!(3),
            json!(""),
            json!("high level"),
            json!("a".repeat(33)),
        ] {
            settings["effort"] = invalid;
            assert!(serde_json::from_value::<StandingConfiguration>(settings.clone()).is_err());
        }
    }

    #[test]
    fn completed_trials_have_an_optional_typed_reason() {
        let mut close = json!({
            "outcome": "completed", "run_id": Uuid::new_v4(), "request_id": Uuid::new_v4(),
            "snapshot": {"sequence": 1, "captured_at": "2026-01-01T00:00:00Z"}
        });
        for expected in [None, Some("refuse_task")] {
            if let Some(reason) = expected {
                close["reason"] = json!(reason);
            }
            let parsed = serde_json::from_value::<Close>(close.clone()).unwrap();
            assert_eq!(serde_json::to_value(parsed).unwrap(), close);
        }
        for invalid in [json!("refused"), json!(null), json!({"refuse_task":null})] {
            close["reason"] = invalid;
            assert!(serde_json::from_value::<Close>(close.clone()).is_err());
        }
    }

    #[test]
    fn stream_events_reject_contradictions() {
        let valid = json!({
            "schema_version": 1,
            "sequence": 1,
            "captured_at": "2026-01-01T00:00:00Z",
            "session_id": "s1",
            "kind": "assistant_message",
            "iteration": 0,
            "text": "visible text"
        });
        for valid in [
            valid,
            json!({"schema_version": 1, "sequence": 2, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "system_message", "text": "guidance"}),
            json!({"schema_version": 1, "sequence": 3, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "user_message", "iteration": 0, "text": "task brief"}),
            json!({"schema_version": 1, "sequence": 4, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "tool_call", "tool_call_id": "tc", "tool_name": "http", "tool_code": "http", "text": "{}"}),
            json!({"schema_version": 1, "sequence": 5, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "tool_result", "tool_call_id": "tc", "tool_name": "http", "tool_code": "http", "outcome": "success", "text": "HTTP 200"}),
            json!({"schema_version": 1, "sequence": 6, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_end", "outcome": "error", "text": "Model iteration limit reached"}),
            json!({"schema_version": 1, "sequence": 7, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "iteration_end", "iteration": 2, "outcome": "error", "text": "Model inference failed: provider unavailable"}),
        ] {
            assert!(
                serde_json::from_value::<StreamEvent>(valid)
                    .unwrap()
                    .validate()
                    .is_ok()
            );
        }
        for invalid in [
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_end", "text": "refuse_task"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "iteration_end", "iteration": 1, "text": "refuse_task"}),
            json!({"schema_version": 2, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_start"}),
            json!({"schema_version": 1, "sequence": 0, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_start"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "S1", "kind": "session_start"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_start", "text": "hidden"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "assistant_message"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "assistant_message", "text": ""}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "tool_call", "tool_call_id": "tc"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "status", "path": "/secret"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "system_message"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "user_message", "text": "x", "tool_name": "http"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "tool_call", "tool_call_id": "tc", "tool_name": "Bad Name", "tool_code": "http"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "kind": "session_end", "outcome": "http_error"}),
        ] {
            if let Ok(event) = serde_json::from_value::<StreamEvent>(invalid) {
                assert!(event.validate().is_err(), "accepted invalid stream record");
            }
        }
    }

    #[test]
    fn activity_events_enforce_kind_phase_and_bounds() {
        assert!(
            serde_json::from_value::<ActivityEvent>(json!({
                "schema_version": 1,
                "sequence": 1,
                "captured_at": "2026-01-01T00:00:00Z",
                "session_id": "s1",
                "event_id": "a1",
                "attempt_id": "t1",
                "phase": "start",
                "kind": "tool",
                "tool_code": "http"
            }))
            .unwrap()
            .validate()
            .is_ok()
        );
        for invalid in [
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "start", "kind": "tool", "tool_code": "http", "outcome": "success"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "end", "kind": "tool", "tool_code": "http"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "start", "kind": "http", "method": "GET"}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "start", "kind": "http", "method": "GET", "destination_class": "target", "status": 200}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "end", "kind": "http", "method": "GET", "destination_class": "network", "outcome": "success", "duration_ms": 1}),
            json!({"schema_version": 1, "sequence": 1, "captured_at": "2026-01-01T00:00:00Z", "session_id": "s1", "event_id": "a1", "attempt_id": "t1", "phase": "start", "kind": "inference", "provider": "Bad Provider", "model": "m"}),
        ] {
            if let Ok(event) = serde_json::from_value::<ActivityEvent>(invalid) {
                assert!(
                    event.validate().is_err(),
                    "accepted invalid activity record"
                );
            }
        }
        assert!(
            serde_json::from_value::<ActivityEvent>(json!({
                "schema_version": 1,
                "sequence": 1,
                "captured_at": "2026-01-01T00:00:00Z",
                "session_id": "s1",
                "event_id": "a1",
                "attempt_id": "h1",
                "parent_attempt_id": "t1",
                "phase": "end",
                "kind": "http",
                "method": "GET",
                "destination_class": "target",
                "status": 200,
                "outcome": "success",
                "duration_ms": 12,
                "request_bytes": 0,
                "response_bytes": 42
            }))
            .unwrap()
            .validate()
            .is_ok()
        );
        assert!(
            serde_json::from_value::<ActivityEvent>(json!({
                "schema_version": 1,
                "sequence": 1,
                "captured_at": "2026-01-01T00:00:00Z",
                "session_id": "s1",
                "event_id": "a1",
                "attempt_id": "h1",
                "phase": "end",
                "kind": "http",
                "method": "POST",
                "destination_class": "provider",
                "status": 200,
                "outcome": "success",
                "duration_ms": 5
            }))
            .unwrap()
            .validate()
            .is_ok()
        );
    }
}
