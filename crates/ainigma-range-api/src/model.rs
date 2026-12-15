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

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RegisteredChallenge {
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
pub struct VersionedTask {
    pub task_id: Uuid,
    pub task_key: String,
    pub version: String,
    #[schema(required = true)]
    pub previous_version: Option<String>,
    pub image_digest: String,
    pub points: u32,
    #[schema(required = true)]
    pub max_concurrent_sessions: Option<u32>,
    #[schema(required = true)]
    pub bucket_capacity: Option<u32>,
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

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(tag = "outcome", rename_all = "snake_case", deny_unknown_fields)]
pub enum Close {
    Completed {
        run_id: Uuid,
        request_id: Uuid,
        snapshot: Snapshot,
    },
    Cancelled {
        run_id: Uuid,
        request_id: Uuid,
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
    pub run_id: Uuid,
    pub task_id: Uuid,
    pub release_id: Uuid,
    pub agent_id: Uuid,
    pub agent_name: String,
    /// Only ranked standings entries have a position.
    #[schema(value_type = Option<u32>, required = true, minimum = 1)]
    pub rank: Option<std::num::NonZeroU32>,
    pub status: Status,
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
    /// Only a live, ready instance in a single-run response has a gateway endpoint.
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

// The same report fields appear on the board, but it never discloses a live URL.
// Derive the public schema from Run so every new metric has one definition.
#[derive(Deserialize, Serialize)]
#[serde(transparent)]
pub struct Standing(Run);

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
