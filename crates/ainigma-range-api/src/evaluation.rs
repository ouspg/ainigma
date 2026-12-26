//! A plan is immutable. Trial clocks and scores belong to the existing range runs.
pub(crate) use ainigma_range_api::policy::{EXECUTION, ExecutionPolicy, PolicyLimit};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    ffi::OsStr,
    num::NonZeroU32,
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use time::OffsetDateTime;
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    catalog::{token, valid_model_id},
    compatible::ProviderDiagnostic,
    error::Error,
    model::StandingConfiguration,
    tool_calling::{
        InferenceMessage, InferenceRole, InferenceTool, MAX_ENCRYPTED_REASONING_BYTES,
        MAX_INFERENCE_BYTES, MAX_INFERENCE_MESSAGES, MAX_INFERENCE_TOOLS, MAX_MESSAGE_BYTES,
        MAX_REASONING_ITEMS, MAX_THINKING_BYTES, MAX_TOOL_ARGUMENT_BYTES, MAX_TOOL_CALL_BYTES,
        MAX_TOOL_CALLS, MAX_TOOL_SCHEMA_BYTES, ToolCallingMode, valid_encrypted_reasoning,
        valid_tool_call_id, valid_tool_name,
    },
};

fn default_true() -> bool {
    true
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum HarnessTool {
    Http,
    Shell,
}

impl HarnessTool {
    pub(crate) fn is_supported(self) -> bool {
        matches!(self, Self::Http | Self::Shell)
    }
}

fn default_tools() -> Vec<HarnessTool> {
    vec![HarnessTool::Http]
}

#[derive(Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[serde(deny_unknown_fields)]
pub struct EvaluationConfiguration {
    pub provider: String,
    pub model: String,
    pub harness: String,
    #[serde(default, deserialize_with = "crate::model::string_enum")]
    pub tool_calling: ToolCallingMode,
    #[serde(
        default = "default_tools",
        deserialize_with = "crate::model::string_enums"
    )]
    #[schema(min_items = 1, max_items = 8)]
    pub tools: Vec<HarnessTool>,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub effort: Option<String>,
    #[schema(minimum = 1)]
    repetitions: u8,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1)]
    pub iteration_limit: Option<u32>,
    #[serde(default = "default_true")]
    pub show_time_remaining: bool,
    #[serde(default = "default_true")]
    pub show_stage_count: bool,
    #[schema(minimum = 1)]
    timeout_seconds: u32,
}

impl EvaluationConfiguration {
    pub fn validate(&self) -> Result<(), Error> {
        if !token(&self.provider, 64, b"._-")
            || !token(&self.harness, 64, b"._-")
            || !valid_model_id(&self.model)
            || self
                .effort
                .as_ref()
                .is_some_and(|level| !token(level, 32, b"_-"))
            || !self.tool_calling.is_supported()
            || !(1..=8).contains(&self.tools.len())
            || self.tools.iter().collect::<HashSet<_>>().len() != self.tools.len()
            || self.tools.iter().any(|tool| !tool.is_supported())
            || self.iteration_limit == Some(0)
            || self.repetitions == 0
            || self.timeout_seconds == 0
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

/// Reusable runner settings. The release and challenges are chosen at launch.
#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AgentRunner {
    #[serde(deserialize_with = "crate::model::object")]
    pub configuration: EvaluationConfiguration,
    max_parallel_challenges: PolicyLimit,
    max_parallel_repetitions: PolicyLimit,
}

fn execution_policy() -> ExecutionPolicy {
    *EXECUTION
}

fn default_runner_slots() -> PolicyLimit {
    const { PolicyLimit(NonZeroU32::new(4).unwrap()) }
}

pub fn runner_slots(value: Option<&OsStr>) -> Result<PolicyLimit, &'static str> {
    let Some(value) = value else {
        return Ok(default_runner_slots());
    };
    value
        .to_str()
        .and_then(|s| s.parse::<NonZeroU32>().ok().filter(|n| n.to_string() == s))
        .map(PolicyLimit)
        .ok_or("invalid RANGE_RUNNER_SLOTS")
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationPolicy {
    pub max_configurations: PolicyLimit,
    pub max_tasks: PolicyLimit,
    pub max_repetitions: PolicyLimit,
    pub max_iteration_limit: PolicyLimit,
    /// Ceiling for saved settings. Plans also respect the selected release duration.
    pub max_timeout_seconds: PolicyLimit,
    pub max_trials: PolicyLimit,
    /// Per-agent capacity shared by ordinary runs and evaluation trials.
    pub max_active_runs: PolicyLimit,
    /// State changes per agent key in a rolling minute, excluding admissions and inference.
    pub max_agent_mutations_per_minute: PolicyLimit,
    /// From the start of provisioning, excluding the artifact queue.
    pub provisioning_timeout_seconds: PolicyLimit,
    /// Maximum lifetime from sandbox allocation, further limited by the trial deadline.
    pub max_absolute_lifetime_seconds: PolicyLimit,
    pub global_resource_limit: PolicyLimit,
    pub max_concurrent_provisioning: PolicyLimit,
    /// Each successful renewal starts a new lease period.
    pub runner_lease_seconds: PolicyLimit,
    #[serde(
        default = "execution_policy",
        deserialize_with = "crate::model::reject_derived"
    )]
    #[schema(required = true, read_only)]
    pub execution: ExecutionPolicy,
    /// Configured concurrent trial slots across all managed runners.
    #[serde(
        default = "default_runner_slots",
        deserialize_with = "crate::model::reject_derived"
    )]
    #[schema(required = true, read_only)]
    pub runner_slots: PolicyLimit,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationRequest {
    request_id: Uuid,
    release_id: Uuid,
    agent_id: Uuid,
    /// Distinct challenges that may run together in this plan. Defaults to one.
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1)]
    max_parallel_challenges: Option<u32>,
    /// Concurrent repetitions of one configuration per challenge. Defaults to one.
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, minimum = 1)]
    max_parallel_repetitions: Option<u32>,
    #[schema(min_items = 1)]
    task_ids: Vec<Uuid>,
    #[serde(deserialize_with = "crate::model::objects")]
    #[schema(min_items = 1)]
    pub configurations: Vec<EvaluationConfiguration>,
}

impl EvaluationRequest {
    pub fn validate(&self) -> Result<(), Error> {
        // The HTTP body is bounded. Validate shape here and leave changeable
        // plan limits to admission, after exact-retry recovery.
        if self.task_ids.is_empty()
            || self.max_parallel_challenges == Some(0)
            || self.max_parallel_repetitions == Some(0)
            || self.task_ids.iter().collect::<HashSet<_>>().len() != self.task_ids.len()
            || self.configurations.is_empty()
            || self.configurations.iter().collect::<HashSet<_>>().len() != self.configurations.len()
        {
            return Err(Error::InvalidInput);
        }
        self.configurations
            .iter()
            .try_for_each(EvaluationConfiguration::validate)
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationId {
    pub evaluation_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum EvaluationStatus {
    Queued,
    Running,
    Completed,
    Cancelled,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationSummary {
    pub operator_id: Option<Uuid>,
    pub operator_name: Option<String>,
    /// Private agents have a release-scoped grouping ID and no management link.
    agent_private: Option<bool>,
    evaluation_id: Uuid,
    agent_id: Uuid,
    release_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    created_at: OffsetDateTime,
    status: EvaluationStatus,
    /// Model and harness for each immutable configuration in plan order.
    #[serde(deserialize_with = "crate::model::objects")]
    #[schema(min_items = 1, max_items = 8)]
    configurations: Vec<StandingConfiguration>,
    max_parallel_challenges: PolicyLimit,
    max_parallel_repetitions: PolicyLimit,
    trial_count: u32,
    finished_count: u32,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationOperator {
    operator_id: Uuid,
    operator_name: String,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationList {
    operators: Vec<EvaluationOperator>,
    #[schema(max_items = 30)]
    evaluations: Vec<EvaluationSummary>,
    #[schema(required = true)]
    next_after: Option<Uuid>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum TrialStatus {
    Queued,
    Running,
    Completed,
    Expired,
    Cancelled,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
enum TelemetryWarning {
    StorageFull,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum TraceChannel {
    Activity,
    Stream,
}

// This advisory signal must work while PostgreSQL cannot accept writes. Never
// retain credentials, payloads or diagnostics, or change the write's outcome.
#[derive(Default)]
pub struct TelemetryWarnings {
    failures: Mutex<HashMap<(Uuid, TraceChannel), Instant>>,
}

impl TelemetryWarnings {
    const TTL: Duration = Duration::from_secs(30);
    const CAPACITY: usize = 1024;

    pub fn observe<T>(&self, id: Uuid, channel: TraceChannel, result: &Result<T, Error>) {
        let mut failures = self.failures.lock().unwrap_or_else(PoisonError::into_inner);
        match result {
            Err(Error::StorageFull) => {
                let now = Instant::now();
                failures.retain(|_, until| *until > now);
                failures.insert((id, channel), now + Self::TTL);
                if failures.len() > Self::CAPACITY
                    && let Some((&oldest, _)) = failures.iter().min_by_key(|(_, until)| **until)
                {
                    failures.remove(&oldest);
                }
            }
            Ok(_) => {
                failures.remove(&(id, channel));
            }
            Err(_) => {}
        }
    }

    // Only annotate runs already selected by the operator's authorized query.
    pub fn annotate(&self, detail: &mut EvaluationDetail, now: Instant) {
        let failures = self.failures.lock().unwrap_or_else(PoisonError::into_inner);
        let failed = |id| {
            [TraceChannel::Activity, TraceChannel::Stream]
                .into_iter()
                .any(|channel| {
                    failures
                        .get(&(id, channel))
                        .is_some_and(|until| *until > now)
                })
        };
        for trial in &mut detail.trials {
            trial.telemetry_warning = (matches!(trial.status, TrialStatus::Running)
                && trial.run_id.is_some_and(failed))
            .then_some(TelemetryWarning::StorageFull);
        }
    }
}

// A diagnostic can contain private text. Keep only the most recent failure
// in this process, separate from the durable run reason and agent responses.
#[derive(Default)]
pub struct ProviderDiagnostics {
    recent: Mutex<HashMap<Uuid, RecentFailure>>,
}

struct RecentFailure {
    owner: Uuid,
    until: Instant,
    diagnostic: Box<ProviderDiagnostic>,
}

impl ProviderDiagnostics {
    const TTL: Duration = Duration::from_secs(3600);
    const CAPACITY: usize = 1024;

    pub fn clear(&self, run: Uuid) {
        self.recent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&run);
    }

    pub fn record(&self, run: Uuid, owner: Uuid, diagnostic: Box<ProviderDiagnostic>) {
        let mut recent = self.recent.lock().unwrap_or_else(PoisonError::into_inner);
        recent.insert(
            run,
            RecentFailure {
                owner,
                until: Instant::now() + Self::TTL,
                diagnostic,
            },
        );
        if recent.len() > Self::CAPACITY
            && let Some((&oldest, _)) = recent.iter().min_by_key(|(_, entry)| entry.until)
        {
            recent.remove(&oldest);
        }
    }

    pub fn expire(&self, now: Instant) {
        self.recent
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .retain(|_, entry| entry.until > now);
    }

    // Permission to view a shared evaluation does not confer ownership.
    pub fn annotate(&self, detail: &mut EvaluationDetail, viewer: Uuid, now: Instant) {
        let recent = self.recent.lock().unwrap_or_else(PoisonError::into_inner);
        for trial in &mut detail.trials {
            trial.provider_diagnostic = trial
                .run_id
                .and_then(|id| recent.get(&id))
                .filter(|entry| {
                    detail.operator_id == Some(viewer)
                        && entry.owner == viewer
                        && entry.until > now
                        && trial.deleted != Some(true)
                        && !matches!(trial.status, TrialStatus::Completed | TrialStatus::Queued)
                })
                .map(|entry| entry.diagnostic.clone());
        }
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationTrial {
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
    /// A removed run remains terminal and cannot be scheduled again.
    deleted: Option<bool>,
    pricing: Option<crate::model::RecordedPricing>,
    configuration_index: u8,
    repetition: u8,
    task_id: Uuid,
    task_key: String,
    #[schema(required = true)]
    run_id: Option<Uuid>,
    status: TrialStatus,
    /// A recent telemetry or stream write failed while this trial was running.
    #[serde(
        default,
        deserialize_with = "crate::model::reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, read_only)]
    telemetry_warning: Option<TelemetryWarning>,
    /// Recent, private provider failure details for the evaluation owner only.
    #[serde(
        default,
        deserialize_with = "crate::model::reject_derived",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false, read_only)]
    provider_diagnostic: Option<Box<ProviderDiagnostic>>,
    #[schema(max_length = 32768)]
    reason: Option<String>,
    #[schema(required = true)]
    points: Option<f64>,
    max_points: u32,
    #[schema(required = true)]
    elapsed_ms: Option<u64>,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationAverage {
    configuration_index: u8,
    task_id: Uuid,
    planned: u32,
    finished: u32,
    #[schema(required = true)]
    mean_points: Option<f64>,
    #[schema(required = true)]
    mean_elapsed_ms: Option<f64>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationDetail {
    pub operator_id: Option<Uuid>,
    pub operator_name: Option<String>,
    /// Private agents have a release-scoped grouping ID and no management link.
    agent_private: Option<bool>,
    evaluation_id: Uuid,
    agent_id: Uuid,
    release_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    created_at: OffsetDateTime,
    status: EvaluationStatus,
    max_parallel_challenges: PolicyLimit,
    max_parallel_repetitions: PolicyLimit,
    configurations: Vec<EvaluationConfiguration>,
    trials: Vec<EvaluationTrial>,
    #[serde(default, deserialize_with = "crate::model::reject_derived")]
    #[schema(required = true, read_only)]
    averages: Vec<EvaluationAverage>,
}

impl EvaluationDetail {
    // Never mix tasks or settings. An expiry contributes its actual award and
    // duration. Queued, active and cancelled work remains visible separately.
    pub fn summarize(&mut self) -> Result<(), Error> {
        let mut groups = BTreeMap::new();
        for trial in &self.trials {
            let group = groups
                .entry((trial.configuration_index, trial.task_id))
                .or_insert_with(Vec::new);
            group.push(trial);
        }
        let mut averages = Vec::new();
        for ((configuration_index, task_id), trials) in groups {
            let config = self
                .configurations
                .get(usize::from(configuration_index))
                .ok_or(Error::Internal)?;
            if trials.len() != usize::from(config.repetitions) {
                return Err(Error::Internal);
            }
            let mut finished = 0;
            let mut points = 0.0;
            let mut elapsed = 0.0;
            for trial in trials {
                if matches!(trial.status, TrialStatus::Completed | TrialStatus::Expired) {
                    finished += 1;
                    points += trial.points.ok_or(Error::Internal)?;
                    elapsed += trial.elapsed_ms.ok_or(Error::Internal)? as f64;
                }
            }
            let mean = |sum: f64| (finished > 0).then(|| sum / f64::from(finished));
            averages.push(EvaluationAverage {
                configuration_index,
                task_id,
                planned: config.repetitions.into(),
                finished,
                mean_points: mean(points),
                mean_elapsed_ms: mean(elapsed),
            });
        }
        self.averages = averages;
        Ok(())
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationClaim {
    request_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationAssignment {
    #[schema(required = true)]
    pub trial: Option<AssignedTrial>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AssignedTrial {
    #[serde(
        default,
        deserialize_with = "crate::model::present_object",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    runner_limits: Option<crate::model::RunnerLimits>,
    evaluation_id: Uuid,
    run_id: Uuid,
    task_id: Uuid,
    task_key: String,
    release_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    started_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub deadline_at: OffsetDateTime,
    pub configuration: EvaluationConfiguration,
}

#[derive(Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationInference {
    pub run_id: Uuid,
    #[serde(default, deserialize_with = "crate::model::present")]
    #[schema(nullable = false, min_length = 1, max_length = 15000)]
    pub prompt: Option<String>,
    #[serde(default, deserialize_with = "crate::model::present_objects")]
    #[schema(nullable = false, min_items = 1, max_items = 128)]
    pub messages: Option<Vec<InferenceMessage>>,
    #[serde(default, deserialize_with = "crate::model::present_objects")]
    #[schema(nullable = false, min_items = 1, max_items = 16)]
    pub tools: Option<Vec<InferenceTool>>,
}

impl EvaluationInference {
    /// Validate before reserving a paid grant, so malformed requests never
    /// consume one of the trial's limited inference requests.
    pub fn validate(&self) -> Result<(), Error> {
        self.validate_with(false)
    }

    /// Validate a Responses chat request over the private plan pipe, where
    /// stateless encrypted reasoning items replace plaintext Chat Completions thinking.
    pub(crate) fn validate_plan(&self) -> Result<(), Error> {
        self.validate_with(true)
    }

    fn validate_with(&self, encrypted_reasoning: bool) -> Result<(), Error> {
        match (&self.prompt, &self.messages) {
            (Some(prompt), None) => {
                if self.tools.is_some() || prompt.len() > 15_000 || prompt.trim().is_empty() {
                    return Err(Error::InvalidInput);
                }
            }
            (None, Some(messages)) => {
                if !(1..=MAX_INFERENCE_MESSAGES).contains(&messages.len()) {
                    return Err(Error::InvalidInput);
                }
                let tools = match &self.tools {
                    Some(tools) if tools.is_empty() || tools.len() > MAX_INFERENCE_TOOLS => {
                        return Err(Error::InvalidInput);
                    }
                    Some(tools) => tools.as_slice(),
                    None => &[],
                };
                let mut tool_names = HashSet::new();
                let mut tool_bytes = 0usize;
                for tool in tools {
                    if !valid_tool_name(&tool.name)
                        || !tool_names.insert(tool.name.as_str())
                        || tool.description.trim().is_empty()
                        || tool.description.len() > 1024
                        || !tool.input_schema.is_object()
                    {
                        return Err(Error::InvalidInput);
                    }
                    let schema =
                        serde_json::to_vec(&tool.input_schema).map_err(|_| Error::InvalidInput)?;
                    if schema.len() > MAX_TOOL_SCHEMA_BYTES {
                        return Err(Error::InvalidInput);
                    }
                    tool_bytes += schema.len() + tool.name.len() + tool.description.len() + 64;
                    if tool_bytes > MAX_INFERENCE_BYTES {
                        return Err(Error::InvalidInput);
                    }
                }
                let mut bytes = tool_bytes;
                let mut pending = HashSet::new();
                for message in messages {
                    // Tool outputs must immediately follow the assistant
                    // message that invoked them.
                    if !pending.is_empty() && !matches!(message.role, InferenceRole::Tool) {
                        return Err(Error::InvalidInput);
                    }
                    let mut add = 64usize;
                    match message.role {
                        InferenceRole::System | InferenceRole::User => {
                            if message.tool_calls.is_some()
                                || message.tool_call_id.is_some()
                                || message.thinking.is_some()
                                || message.reasoning_items.is_some()
                            {
                                return Err(Error::InvalidInput);
                            }
                            let content = message.content.as_deref().ok_or(Error::InvalidInput)?;
                            if content.trim().is_empty() || content.len() > MAX_MESSAGE_BYTES {
                                return Err(Error::InvalidInput);
                            }
                            add += content.len();
                        }
                        InferenceRole::Assistant => {
                            if message.tool_call_id.is_some() {
                                return Err(Error::InvalidInput);
                            }
                            let content_ok = match &message.content {
                                Some(content) => {
                                    if content.len() > MAX_MESSAGE_BYTES {
                                        return Err(Error::InvalidInput);
                                    }
                                    add += content.len();
                                    !content.trim().is_empty()
                                }
                                None => false,
                            };
                            if let Some(thinking) = &message.thinking {
                                if encrypted_reasoning
                                    || thinking.trim().is_empty()
                                    || thinking.len() > MAX_THINKING_BYTES
                                {
                                    return Err(Error::InvalidInput);
                                }
                                add += thinking.len();
                            }
                            if let Some(items) = &message.reasoning_items {
                                if !encrypted_reasoning
                                    || items.is_empty()
                                    || items.len() > MAX_REASONING_ITEMS
                                {
                                    return Err(Error::InvalidInput);
                                }
                                let mut encrypted_bytes = 0usize;
                                for item in items {
                                    if item.id.as_deref().is_some_and(|id| !valid_tool_call_id(id))
                                        || !valid_encrypted_reasoning(&item.encrypted_content)
                                    {
                                        return Err(Error::InvalidInput);
                                    }
                                    encrypted_bytes += item.encrypted_content.len();
                                    if encrypted_bytes > MAX_ENCRYPTED_REASONING_BYTES {
                                        return Err(Error::InvalidInput);
                                    }
                                    add += item.encrypted_content.len()
                                        + item.id.as_deref().map_or(0, str::len)
                                        + 64;
                                }
                            }
                            let mut has_calls = false;
                            if let Some(calls) = &message.tool_calls {
                                if calls.is_empty() || calls.len() > MAX_TOOL_CALLS {
                                    return Err(Error::InvalidInput);
                                }
                                has_calls = true;
                                let mut ids = HashSet::new();
                                let mut arg_bytes = 0usize;
                                let mut call_bytes = 0usize;
                                for call in calls {
                                    if !valid_tool_call_id(&call.id)
                                        || !ids.insert(call.id.as_str())
                                        || pending.contains(call.id.as_str())
                                        || !valid_tool_name(&call.name)
                                        || !tool_names.contains(call.name.as_str())
                                        || !call.arguments.is_object()
                                    {
                                        return Err(Error::InvalidInput);
                                    }
                                    let arguments = serde_json::to_vec(&call.arguments)
                                        .map_err(|_| Error::InvalidInput)?;
                                    if arguments.len() > MAX_TOOL_ARGUMENT_BYTES {
                                        return Err(Error::InvalidInput);
                                    }
                                    arg_bytes += arguments.len();
                                    if arg_bytes > MAX_TOOL_CALL_BYTES {
                                        return Err(Error::InvalidInput);
                                    }
                                    call_bytes +=
                                        arguments.len() + call.id.len() + call.name.len() + 64;
                                    pending.insert(call.id.as_str());
                                }
                                add += call_bytes;
                            }
                            if !content_ok && !has_calls {
                                return Err(Error::InvalidInput);
                            }
                        }
                        InferenceRole::Tool => {
                            if message.tool_calls.is_some()
                                || message.thinking.is_some()
                                || message.reasoning_items.is_some()
                            {
                                return Err(Error::InvalidInput);
                            }
                            let id = message.tool_call_id.as_deref().ok_or(Error::InvalidInput)?;
                            if !valid_tool_call_id(id) || !pending.remove(id) {
                                return Err(Error::InvalidInput);
                            }
                            let content = message.content.as_deref().ok_or(Error::InvalidInput)?;
                            if content.len() > MAX_MESSAGE_BYTES {
                                return Err(Error::InvalidInput);
                            }
                            add += id.len() + content.len();
                        }
                    }
                    bytes = bytes.checked_add(add).ok_or(Error::InvalidInput)?;
                    if bytes > MAX_INFERENCE_BYTES {
                        return Err(Error::InvalidInput);
                    }
                }
                if !pending.is_empty() {
                    return Err(Error::InvalidInput);
                }
                let encoded = serde_json::to_vec(messages).map_err(|_| Error::InvalidInput)?;
                let encoded_tools = serde_json::to_vec(tools).map_err(|_| Error::InvalidInput)?;
                if encoded.len() + encoded_tools.len() > MAX_INFERENCE_BYTES {
                    return Err(Error::InvalidInput);
                }
            }
            _ => return Err(Error::InvalidInput),
        }
        Ok(())
    }
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunnerLeaseResponse {
    #[schema(required = true)]
    pub lease: Option<RunnerLeaseGrant>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunnerLeaseGrant {
    pub lease_id: Uuid,
    pub agent_id: Uuid,
    #[schema(min_length = 67, max_length = 67)]
    pub agent_key: String,
    pub trial: AssignedTrial,
    #[serde(with = "time::serde::rfc3339")]
    pub expires_at: OffsetDateTime,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunnerLeaseRequest {
    pub lease_id: Uuid,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunnerHeartbeatResponse {
    pub valid: bool,
    #[schema(required = true)]
    #[serde(with = "time::serde::rfc3339::option")]
    pub expires_at: Option<OffsetDateTime>,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RunnerReleased {
    pub released: bool,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::JsonObject;
    use serde_json::json;

    #[test]
    fn runner_slots_default_only_when_absent_and_allow_multiple_runners() {
        use std::os::unix::ffi::OsStrExt;

        assert_eq!(runner_slots(None).unwrap().0.get(), 4);
        for count in [1, 16, u32::MAX] {
            let value = count.to_string();
            let slots = runner_slots(Some(OsStr::new(&value))).unwrap();
            assert_eq!(slots.0.get(), count);
        }
        for value in [
            "",
            "0",
            "01",
            "+1",
            "-1",
            " 1",
            "1 ",
            "1.5",
            "1e2",
            "4294967296",
        ] {
            assert!(runner_slots(Some(OsStr::new(value))).is_err(), "{value:?}");
        }
        assert!(runner_slots(Some(OsStr::from_bytes(b"\xff"))).is_err());
    }

    #[test]
    fn evaluation_policy_combines_live_capacity_with_deployed_limits() {
        let mut limits = json!({
            "max_configurations": 8, "max_tasks": 64, "max_repetitions": 10,
            "max_iteration_limit": 100, "max_timeout_seconds": 3600, "max_trials": 256, "max_active_runs": 4,
            "max_agent_mutations_per_minute": 93, "provisioning_timeout_seconds": 77, "max_absolute_lifetime_seconds": 5000,
            "global_resource_limit": 5, "max_concurrent_provisioning": 3, "runner_lease_seconds": 140
        });
        let decode = serde_json::from_value::<JsonObject<EvaluationPolicy>>;
        let JsonObject(mut policy) = decode(limits.clone()).unwrap();
        policy.runner_slots = runner_slots(Some(OsStr::new("2"))).unwrap();
        let mut execution: serde_json::Value = serde_json::from_str(include_str!(
            "../../../cyber-range/client/src/execution-policy.json"
        ))
        .unwrap();
        let fields = execution.as_object_mut().unwrap();
        let provider_overhead = fields
            .remove("range_provider_handler_overhead_seconds")
            .unwrap()
            .as_u64()
            .unwrap();
        let request_overhead = fields
            .remove("range_request_overhead_seconds")
            .unwrap()
            .as_u64()
            .unwrap();
        let provider_handler =
            fields["compatible_request_seconds"].as_u64().unwrap() + provider_overhead;
        let request = fields["range_handler_seconds"]
            .as_u64()
            .unwrap()
            .max(provider_handler)
            + request_overhead;
        fields.insert(
            "range_provider_handler_seconds".into(),
            json!(provider_handler),
        );
        fields.insert("range_request_seconds".into(), json!(request));
        limits["execution"] = execution;
        limits["runner_slots"] = json!(2);
        assert_eq!(serde_json::to_value(policy).unwrap(), limits);
        assert!(decode(limits.clone()).is_err());
        limits.as_object_mut().unwrap().remove("runner_slots");
        assert!(decode(limits.clone()).is_err());
        limits.as_object_mut().unwrap().remove("execution");
        assert!(decode(limits.clone()).is_ok());
        limits["max_active_runs"] = json!(0);
        assert!(decode(limits).is_err());
        assert!(decode(json!([8, 64, 10, 100, 256, 4])).is_err());
    }

    #[test]
    fn telemetry_warnings_are_local_to_running_trials_and_recover_per_channel() {
        let run = Uuid::new_v4();
        let other = Uuid::new_v4();
        let ended = Uuid::new_v4();
        let trial = |run_id: Uuid, status: &str| {
            json!({
                "configuration_index":0, "repetition":1, "task_key":"fixture", "task_id":run_id,
                "run_id":run_id, "status":status, "points":0, "max_points":10, "elapsed_ms":500
            })
        };
        let mut input = json!({
            "evaluation_id":run, "agent_id":run, "release_id":run, "created_at":"2026-01-02T03:04:05Z",
            "status":"running", "max_parallel_challenges":1, "max_parallel_repetitions":1,
            "configurations":[{"provider":"chatgpt","model":"small","harness":"codex","repetitions":1,"timeout_seconds":30}],
            "trials":[trial(run,"running"), trial(other,"running"), trial(ended,"completed")]
        });
        let mut detail: EvaluationDetail = serde_json::from_value(input.clone()).unwrap();
        input["trials"][0]["telemetry_warning"] = json!("storage_full");
        assert!(serde_json::from_value::<EvaluationDetail>(input).is_err());

        let warnings = TelemetryWarnings::default();
        let full = Err::<(), _>(Error::StorageFull);
        warnings.observe(run, TraceChannel::Activity, &full);
        warnings.observe(run, TraceChannel::Stream, &full);
        warnings.observe(ended, TraceChannel::Stream, &full);
        warnings.observe(other, TraceChannel::Stream, &Err::<(), _>(Error::Forbidden));
        warnings.observe(run, TraceChannel::Stream, &Ok(()));
        warnings.annotate(&mut detail, Instant::now());
        let trials = serde_json::to_value(&detail.trials).unwrap();
        assert_eq!(trials[0]["telemetry_warning"], "storage_full");
        for i in [1, 2] {
            assert!(trials[i].get("telemetry_warning").is_none());
        }

        warnings.observe(run, TraceChannel::Activity, &Ok(()));
        warnings.annotate(&mut detail, Instant::now());
        assert!(detail.trials[0].telemetry_warning.is_none());
        warnings.observe(run, TraceChannel::Stream, &full);
        warnings.annotate(&mut detail, Instant::now());
        assert!(detail.trials[0].telemetry_warning.is_some());
        warnings.annotate(&mut detail, Instant::now() + TelemetryWarnings::TTL);
        assert!(detail.trials[0].telemetry_warning.is_none());
    }

    #[test]
    fn provider_details_require_both_owners_and_expire_even_after_a_run_ends() {
        let run = Uuid::new_v4();
        let owner = Uuid::new_v4();
        let other = Uuid::new_v4();
        let mut input = json!({
            "evaluation_id":run, "operator_id":owner, "agent_id":run, "release_id":run,
            "created_at":"2026-01-02T03:04:05Z", "status":"completed",
            "max_parallel_challenges":1, "max_parallel_repetitions":1,
            "configurations":[{"provider":"compatible-test","model":"small","harness":"ainigma-acp-v2","repetitions":1,"timeout_seconds":30}],
            "trials":[{"configuration_index":0, "repetition":1, "task_key":"fixture", "task_id":run,
                "run_id":run, "status":"cancelled", "points":0, "max_points":10, "elapsed_ms":500}]
        });
        let mut detail: EvaluationDetail = serde_json::from_value(input.clone()).unwrap();
        input["trials"][0]["provider_diagnostic"] = json!({"message":"untrusted"});
        assert!(serde_json::from_value::<EvaluationDetail>(input).is_err());
        let diagnostics = ProviderDiagnostics::default();
        diagnostics.record(run, owner, Box::default());
        let visible = |detail: &mut EvaluationDetail, viewer| {
            diagnostics.annotate(detail, viewer, Instant::now());
            serde_json::to_value(&*detail).unwrap()["trials"][0]
                .get("provider_diagnostic")
                .is_some()
        };
        assert!(visible(&mut detail, owner));
        assert!(!visible(&mut detail, other));
        detail.operator_id = Some(other);
        assert!(!visible(&mut detail, other));
        assert!(!visible(&mut detail, owner));
        detail.operator_id = Some(owner);
        detail.trials[0].deleted = Some(true);
        assert!(!visible(&mut detail, owner));
        detail.trials[0].deleted = Some(false);
        detail.trials[0].status = TrialStatus::Completed;
        assert!(!visible(&mut detail, owner));
        detail.trials[0].status = TrialStatus::Cancelled;
        diagnostics.clear(run);
        assert!(!visible(&mut detail, owner));
        diagnostics.record(run, owner, Box::default());
        let expired = Instant::now() + ProviderDiagnostics::TTL;
        diagnostics.annotate(&mut detail, owner, expired);
        assert!(detail.trials[0].provider_diagnostic.is_none());
        diagnostics.expire(expired);
        assert!(!visible(&mut detail, owner));
    }

    #[test]
    fn only_observed_outcomes_contribute_to_each_mean() {
        let id = Uuid::new_v4();
        let config = json!({"provider":"chatgpt","model":"small","harness":"codex","repetitions":3,"timeout_seconds":30});
        let mut second = config.clone();
        second["effort"] = json!("high");
        let trial =
            |index: u8, rep: u8, status: &str, points: Option<f64>, elapsed_ms: Option<u64>| {
                json!({
                    "configuration_index":index,"repetition":rep,"task_key":"fixture","task_id":id,
                    "run_id":if status=="queued"{None}else{Some(Uuid::new_v4())},
                    "status":status,"points":points,"max_points":10,"elapsed_ms":elapsed_ms
                })
            };
        let mut detail: EvaluationDetail = serde_json::from_value(json!({
            "evaluation_id":id,"agent_id":id,"release_id":id,"created_at":"2026-01-02T03:04:05Z",
            "status":"running","max_parallel_challenges":1,"max_parallel_repetitions":1,"configurations":[config,second],
            "trials":[
                trial(0,1,"completed",Some(8.5),Some(1000)),
                trial(0,2,"expired",Some(2.0),Some(30000)),
                trial(0,3,"cancelled",Some(0.0),Some(100)),
                trial(1,1,"running",Some(0.0),Some(6000)),
                trial(1,2,"queued",None,None),
                trial(1,3,"queued",None,None),
            ]
        }))
        .unwrap();
        detail.summarize().ok().unwrap();
        assert_eq!(detail.averages.len(), 2);
        let first = &detail.averages[0];
        assert_eq!((first.planned, first.finished), (3, 2));
        assert_eq!(first.mean_points, Some(5.25));
        assert_eq!(first.mean_elapsed_ms, Some(15500.0));
        let next = &detail.averages[1];
        assert_eq!(
            (next.finished, next.mean_points, next.mean_elapsed_ms),
            (0, None, None)
        );
        detail.trials.pop();
        assert!(matches!(detail.summarize(), Err(Error::Internal)));
    }

    #[test]
    fn inference_accepts_prompt_or_structured_tool_conversations_but_not_mixed_inputs() {
        let run_id = Uuid::new_v4();
        let prompt: EvaluationInference =
            serde_json::from_value(json!({"run_id":run_id,"prompt":"hello"})).unwrap();
        assert!(prompt.validate().is_ok());
        let structured = json!({
            "run_id":run_id,
            "messages":[
                {"role":"system","content":"instructions"},
                {"role":"user","content":"brief"},
                {
                    "role":"assistant",
                    "content":"",
                    "tool_calls":[{
                        "id":"call_1",
                        "name":"http",
                        "arguments":{"method":"GET","path":"/"}
                    }]
                },
                {"role":"tool","tool_call_id":"call_1","content":"HTTP 200\nok"}
            ],
            "tools":[{
                "name":"http",
                "description":"Fetch the assigned target.",
                "inputSchema":{"type":"object","properties":{"path":{"type":"string"}}}
            }]
        });
        let valid: EvaluationInference = serde_json::from_value(structured.clone()).unwrap();
        assert!(valid.validate().is_ok());

        for invalid in [
            json!({"run_id":run_id}),
            json!({"run_id":run_id,"prompt":"hello","messages":[{"role":"user","content":"hi"}]}),
            json!({"run_id":run_id,"prompt":""}),
            json!({"run_id":run_id,"prompt":"x".repeat(15001)}),
            json!({"run_id":run_id,"prompt":"hello","tools":[{
                "name":"http","description":"Fetch.","inputSchema":{"type":"object"}
            }]}),
            json!({"run_id":run_id,"messages":[{"role":"assistant","content":""}]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"","tool_calls":[{
                    "id":"call_1","name":"http","arguments":{}
                }]}
            ],"tools":[{
                "name":"http","description":"Fetch.","inputSchema":{"type":"object"}
            }]}),
            json!({"run_id":run_id,"messages":[
                {"role":"tool","tool_call_id":"call_1","content":"result"}
            ],"tools":[{
                "name":"http","description":"Fetch.","inputSchema":{"type":"object"}
            }]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"","tool_calls":[{
                    "id":"call_1","name":"other","arguments":{}
                }]}
            ],"tools":[{
                "name":"http","description":"Fetch.","inputSchema":{"type":"object"}
            }]}),
            json!({"run_id":run_id,"messages":[
                {"role":"user","content":"hi","thinking":"nope"}
            ]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"hi","thinking":"   "}
            ]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"hi","reasoning_items":[{"id":"rs_1","encrypted_content":"opaque"}]}
            ]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"hi","reasoning_items":[]}
            ]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"hi","reasoning_items":[{"encrypted_content":"bad space"}]}
            ]}),
            json!({"run_id":run_id,"messages":[
                {"role":"assistant","content":"","tool_calls":[{
                    "id":"call_1","name":"http","arguments":{}
                }]},
                {"role":"user","content":"interleaved"},
                {"role":"tool","tool_call_id":"call_1","content":"result"}
            ],"tools":[{
                "name":"http","description":"Fetch.","inputSchema":{"type":"object"}
            }]}),
            json!({"run_id":run_id,"messages":[{"role":"user","content":"hi"}],"tools":[]}),
            json!({"run_id":run_id,"messages":[{"role":"user","content":"hi"}],"tools":[{
                "name":"http","description":"Fetch.","inputSchema":[]
            }]}),
            json!({"run_id":run_id,"messages":[{"role":"user","content":"hi"}],"tools":[
                {"name":"http","description":"Fetch.","inputSchema":{"type":"object"}},
                {"name":"http","description":"Again.","inputSchema":{"type":"object"}}
            ]}),
        ] {
            let input: EvaluationInference = serde_json::from_value(invalid).unwrap();
            assert!(matches!(input.validate(), Err(Error::InvalidInput)));
        }
    }

    #[test]
    fn tool_calling_configuration_defaults_for_legacy_and_round_trips() {
        let legacy: EvaluationConfiguration = serde_json::from_value(json!({
            "provider":"compatible-fixture",
            "model":"model",
            "harness":"ainigma-acp-v2",
            "repetitions":1,
            "timeout_seconds":30,
            "iteration_limit":50
        }))
        .unwrap();
        assert_eq!(legacy.tool_calling, ToolCallingMode::OpenAiChat);
        assert_eq!(legacy.tools, vec![HarnessTool::Http]);
        assert_eq!(legacy.iteration_limit, Some(50));
        assert!(legacy.show_time_remaining);
        assert!(legacy.show_stage_count);
        let serialized = serde_json::to_value(&legacy).unwrap();
        assert_eq!(serialized["tool_calling"], json!("openai_chat"));
        assert_eq!(serialized["tools"], json!(["http"]));
        assert_eq!(serialized["show_time_remaining"], json!(true));
        assert_eq!(serialized["show_stage_count"], json!(true));
        let configured: EvaluationConfiguration = serde_json::from_value(json!({
            "provider":"compatible-fixture",
            "model":"model",
            "harness":"ainigma-acp-v2",
            "tools":["http","shell"],
            "repetitions":1,
            "timeout_seconds":30
        }))
        .unwrap();
        assert_eq!(
            configured.tools,
            vec![HarnessTool::Http, HarnessTool::Shell]
        );
        for tools in [
            json!([]),
            json!(["http", "http"]),
            json!(["browser"]),
            json!("http"),
            json!(null),
        ] {
            let config = json!({
                "provider":"compatible-fixture",
                "model":"model",
                "harness":"ainigma-acp-v2",
                "tools":tools,
                "repetitions":1,
                "timeout_seconds":30
            });
            let parsed = serde_json::from_value::<EvaluationConfiguration>(config);
            if parsed.is_err() {
                continue;
            }
            let request = json!({
                "request_id":Uuid::new_v4(),
                "agent_id":Uuid::new_v4(),
                "release_id":Uuid::new_v4(),
                "task_ids":[Uuid::new_v4()],
                "configurations":[parsed.unwrap()]
            });
            let request: EvaluationRequest = serde_json::from_value(request).unwrap();
            assert!(matches!(request.validate(), Err(Error::InvalidInput)));
        }
        let hidden: EvaluationConfiguration = serde_json::from_value(json!({
            "provider":"compatible-fixture",
            "model":"model",
            "harness":"ainigma-acp-v2",
            "repetitions":1,
            "timeout_seconds":30,
            "show_time_remaining":false,
            "show_stage_count":false
        }))
        .unwrap();
        assert!(!hidden.show_time_remaining);
        assert!(!hidden.show_stage_count);
        assert!(
            serde_json::from_value::<EvaluationConfiguration>(json!({
                "provider":"compatible-fixture",
                "model":"model",
                "harness":"ainigma-acp-v2",
                "tool_calling":"unknown",
                "repetitions":1,
                "timeout_seconds":30
            }))
            .is_err()
        );
    }
}
