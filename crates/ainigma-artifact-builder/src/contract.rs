//! Worker-side view of the shared task publication contract.
//!
//! The publisher treats this TOML as the source of truth for points, categories
//! and submission policy and stores the published version in PostgreSQL. This
//! worker consumes build entrypoints, generated flags and outputs. A range
//! contract also declares ingress and supplies the public release inventory.

use crate::MAX_DOWNLOAD_OUTPUTS;
use crate::download::{valid_download_name, valid_media_type, valid_output_key};
use ainigma_task_service::{SandboxLimits, TaskService};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Component, Path};
use thiserror::Error;

const MAX_RANGE_TASKS: usize = 64;
pub(crate) const MAX_RANGE_BYTES: usize = 65_536;
const MAX_SCORE: u32 = 1_000_000;
const MAX_STAGES: usize = 64;
const MAX_OUTPUTS: usize = 64;

#[derive(Debug, Error)]
pub enum ContractError {
    #[error("invalid task contract TOML: {0}")]
    Toml(#[from] toml::de::Error),
    #[error("invalid task contract: {0}")]
    Invalid(String),
}

#[derive(Clone, Debug)]
pub struct TaskBuildContract {
    track_key: String,
    version: String,
    ingress: Option<RangeIngress>,
    tasks: Vec<TaskContract>,
}

#[derive(Clone, Debug)]
struct RangeIngress {
    policy: Ingress,
    duration_seconds: u32,
}

fn default_true() -> bool {
    true
}

fn default_max_concurrent_sessions() -> u32 {
    8
}

fn default_bucket_capacity() -> u32 {
    60
}

fn default_refill_tokens() -> u32 {
    60
}

fn default_refill_period_seconds() -> u32 {
    60
}

fn default_rolling_hour_limit() -> u32 {
    1000
}

fn default_cooldown_initial_seconds() -> u32 {
    5
}

fn default_cooldown_second_seconds() -> u32 {
    15
}

fn default_cooldown_max_seconds() -> u32 {
    60
}

fn default_strike_decay_seconds() -> u32 {
    300
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Ingress {
    ticket_ttl_seconds: u32,
    #[serde(default = "default_true")]
    rate_limit_enabled: bool,
    #[serde(default = "default_max_concurrent_sessions")]
    max_concurrent_sessions: u32,
    #[serde(default = "default_bucket_capacity")]
    bucket_capacity: u32,
    #[serde(default = "default_refill_tokens")]
    refill_tokens: u32,
    #[serde(default = "default_refill_period_seconds")]
    refill_period_seconds: u32,
    #[serde(default = "default_rolling_hour_limit")]
    rolling_hour_limit: u32,
    #[serde(default = "default_cooldown_initial_seconds")]
    cooldown_initial_seconds: u32,
    #[serde(default = "default_cooldown_second_seconds")]
    cooldown_second_seconds: u32,
    #[serde(default = "default_cooldown_max_seconds")]
    cooldown_max_seconds: u32,
    #[serde(default = "default_strike_decay_seconds")]
    strike_decay_seconds: u32,
}

#[derive(Clone, Debug)]
pub struct TaskContract {
    key: String,
    version: String,
    range: Option<RangeTask>,
    backend: TaskBackend,
    service: Option<TaskService>,
    stages: Vec<StageContract>,
    build: Option<BuildContract>,
}

#[derive(Clone, Debug)]
struct RangeTask {
    alias: Option<String>,
    sandbox_limits: Option<SandboxLimits>,
    runner_limits: Option<BTreeMap<String, i32>>,
    points: u32,
    /// Validated paths relative to the build directory, including the entrypoint.
    inputs: BTreeSet<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum TaskBackend {
    Static,
    Artifact,
    Instance,
}

impl TaskBackend {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Static => "static",
            Self::Artifact => "artifact",
            Self::Instance => "instance",
        }
    }
}

#[derive(Clone, Debug)]
pub struct StageContract {
    key: String,
    source: AnswerSource,
    weight: u32,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AnswerSource {
    PureRandom,
    Builder,
}

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FlagContract {
    kind: FlagKind,
}

impl FlagContract {
    pub fn kind(self) -> FlagKind {
        self.kind
    }
}

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlagKind {
    /// Stable across queue redeliveries for one generation.
    PureRandom,
}

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct BuilderAnswerContract {
    kind: BuilderAnswerKind,
}

#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
enum BuilderAnswerKind {
    Builder,
}

#[derive(Clone, Debug)]
pub struct BuildContract {
    directory: String,
    builder: Builder,
    parameters: BTreeMap<String, String>,
    outputs: Vec<OutputContract>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Builder {
    Shell(ShellBuilder),
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ShellBuilder {
    #[serde(default = "default_entrypoint")]
    entrypoint: String,
}

fn default_entrypoint() -> String {
    "entrypoint.sh".to_owned()
}

impl ShellBuilder {
    pub fn entrypoint(&self) -> &str {
        &self.entrypoint
    }
}

#[derive(Clone, Debug)]
pub enum OutputContract {
    Resource {
        key: String,
        path: String,
        name: String,
        media_type: String,
    },
    /// A local Podman image ID written as `sha256:<64 lowercase hex>`.
    Instance { path: String },
    /// UTF-8 text published as JSON instruction data.
    Readme { key: String, path: String },
    /// A JSON object published as instruction data.
    Meta { key: String, path: String },
    /// A required build-local file that is not published.
    Internal { path: String },
}

impl OutputContract {
    pub fn path(&self) -> &str {
        match self {
            Self::Resource { path, .. }
            | Self::Instance { path }
            | Self::Readme { path, .. }
            | Self::Meta { path, .. }
            | Self::Internal { path } => path,
        }
    }

    pub fn key(&self) -> Option<&str> {
        match self {
            Self::Resource { key, .. } | Self::Readme { key, .. } | Self::Meta { key, .. } => {
                Some(key)
            }
            Self::Instance { .. } | Self::Internal { .. } => None,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ContractInput {
    schema_version: u32,
    track_key: String,
    name: String,
    version: String,
    ingress: Option<toml::Table>,
    duration_seconds: Option<u32>,
    categories: Vec<CategoryInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CategoryInput {
    number: u32,
    name: String,
    // Used by the publisher to group tasks; optional for older worker
    // contracts that predate publication grouping.
    category_key: Option<String>,
    tasks: Vec<TaskInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TaskInput {
    id: String,
    alias: Option<String>,
    name: String,
    version: Option<String>,
    backend: TaskBackend,
    // Serde also accepts positional arrays for structs. Require a TOML table.
    service: Option<toml::Table>,
    sandbox_limits: Option<SandboxLimits>,
    runner_limits: Option<BTreeMap<String, i32>>,
    // Teaching points can be fractional and are validated by the publisher.
    points: Option<toml::Value>,
    #[serde(default)]
    required_capabilities: Vec<String>,
    #[serde(default)]
    required_labels: BTreeMap<String, String>,
    #[serde(default)]
    stages: Vec<StageInput>,
    build: Option<BuildInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StageInput {
    id: String,
    weight: Option<u32>,
    required: Option<bool>,
    flag: Option<FlagContract>,
    answer: Option<BuilderAnswerContract>,
    #[serde(default)]
    allow_generated_answer_reuse: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BuildInput {
    directory: String,
    builder: Builder,
    inputs: Option<Vec<String>>,
    #[serde(default)]
    parameters: BTreeMap<String, String>,
    #[serde(default)]
    output: Vec<OutputInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OutputInput {
    kind: OutputKind,
    key: Option<String>,
    name: Option<String>,
    media_type: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum OutputKind {
    Resource(String),
    Instance(String),
    Readme(String),
    Meta(String),
    Internal(String),
}

impl Ingress {
    fn parse(table: toml::Table) -> Result<Self, ContractError> {
        let ingress: Self = table.try_into()?;
        for (name, value, min, max) in [
            ("ticket_ttl_seconds", ingress.ticket_ttl_seconds, 1, 3600),
            (
                "max_concurrent_sessions",
                ingress.max_concurrent_sessions,
                1,
                16,
            ),
            ("bucket_capacity", ingress.bucket_capacity, 1, 60),
            ("refill_tokens", ingress.refill_tokens, 1, 60),
            (
                "refill_period_seconds",
                ingress.refill_period_seconds,
                1,
                3600,
            ),
            ("rolling_hour_limit", ingress.rolling_hour_limit, 1, 1000),
            (
                "cooldown_initial_seconds",
                ingress.cooldown_initial_seconds,
                1,
                3600,
            ),
            (
                "cooldown_second_seconds",
                ingress.cooldown_second_seconds,
                1,
                7200,
            ),
            (
                "cooldown_max_seconds",
                ingress.cooldown_max_seconds,
                1,
                86400,
            ),
            (
                "strike_decay_seconds",
                ingress.strike_decay_seconds,
                60,
                86400,
            ),
        ] {
            if !(min..=max).contains(&value) {
                return invalid(format!("ingress {name} must be between {min} and {max}"));
            }
        }
        if ingress.cooldown_second_seconds < ingress.cooldown_initial_seconds {
            return invalid(
                "ingress cooldown_second_seconds must be at least cooldown_initial_seconds"
                    .to_owned(),
            );
        }
        if ingress.cooldown_max_seconds < ingress.cooldown_second_seconds {
            return invalid(
                "ingress cooldown_max_seconds must be at least cooldown_second_seconds".to_owned(),
            );
        }
        Ok(ingress)
    }
}

impl TaskInput {
    fn range_metadata(&self) -> Result<RangeTask, ContractError> {
        if !self.required_labels.is_empty() || !self.required_capabilities.is_empty() {
            return invalid(format!(
                "range task '{}' declares unsupported worker requirements",
                self.id
            ));
        }
        let Some(build) = &self.build else {
            return invalid(format!("range task '{}' requires a build", self.id));
        };
        // The shared build validator also checks the instance output kind and
        // parameter names. The release format has no other output channels.
        if self.backend != TaskBackend::Instance || build.output.len() != 1 {
            return invalid(format!(
                "range task '{}' requires one instance output",
                self.id
            ));
        }
        if build.parameters.len() > 16
            || build.parameters.values().any(|value| {
                !(1..=128).contains(&value.len())
                    || !value.bytes().all(|b| {
                        b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'/' | b'-')
                    })
            })
        {
            return invalid(format!("invalid range parameters for '{}'", self.id));
        }
        let Builder::Shell(shell) = &build.builder;
        validate_range_path(&build.directory, "build directory")?;
        validate_range_path(shell.entrypoint(), "shell entrypoint")?;
        let mut inputs = BTreeSet::from([shell.entrypoint().to_owned()]);
        for path in build.inputs.as_deref().unwrap_or_default() {
            validate_range_path(path, "build input")?;
            if !inputs.insert(path.clone()) {
                return invalid(format!("duplicate build input '{path}' for '{}'", self.id));
            }
        }
        let points = self
            .points
            .as_ref()
            .and_then(toml::Value::as_integer)
            .and_then(|value| u32::try_from(value).ok())
            .filter(|value| (1..=MAX_SCORE).contains(value))
            .ok_or_else(|| ContractError::Invalid(format!("invalid points for '{}'", self.id)))?;
        if self.stages.is_empty()
            || self.stages.iter().any(|stage| {
                stage.required != Some(true)
                    || !matches!(stage.weight, Some(1..=MAX_SCORE))
                    || !matches!(
                        stage.flag.map(FlagContract::kind),
                        Some(FlagKind::PureRandom)
                    )
            })
        {
            return invalid(format!(
                "range task '{}' requires weighted, required pure_random stages",
                self.id
            ));
        }
        if let Some(limits) = &self.runner_limits
            && (limits.is_empty()
                || limits.iter().any(|(key, value)| match key.as_str() {
                    "memory_mib" => *value < 6,
                    "cpu_percent" | "pids" | "tmp_mib" => *value <= 0,
                    _ => true,
                }))
        {
            return invalid(format!("invalid runner limits for '{}'", self.id));
        }
        Ok(RangeTask {
            alias: self.alias.clone(),
            sandbox_limits: self.sandbox_limits,
            runner_limits: self.runner_limits.clone(),
            points,
            inputs,
        })
    }
}

impl TaskBuildContract {
    /// Explicit teaching and single-track deployments can use a larger file.
    pub fn read(path: &Path) -> Result<Self, String> {
        let file = File::options()
            .read(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY)
            .open(path)
            .map_err(|error| error.to_string())?;
        if !file
            .metadata()
            .map_err(|error| error.to_string())?
            .is_file()
        {
            return Err("contract must be a regular file".into());
        }
        Self::read_file(file, 1024 * 1024)
    }

    pub(crate) fn read_range(file: impl Read) -> Result<Self, String> {
        let contract = Self::read_file(file, MAX_RANGE_BYTES)?;
        if !contract.is_range() {
            return Err("challenge.toml must declare a range contract with [ingress]".into());
        }
        Ok(contract)
    }

    fn read_file(file: impl Read, limit: usize) -> Result<Self, String> {
        let mut source = String::new();
        file.take(limit as u64 + 1)
            .read_to_string(&mut source)
            .map_err(|error| error.to_string())?;
        if source.len() > limit {
            return Err(format!("contract exceeds {limit} bytes"));
        }
        Self::parse(&source).map_err(|error| error.to_string())
    }

    pub fn parse(source: &str) -> Result<Self, ContractError> {
        let input: ContractInput = toml::from_str(source)?;
        if input.schema_version != 3 {
            return invalid(format!(
                "unsupported schema_version {}; expected 3",
                input.schema_version
            ));
        }
        validate_track_key(&input.track_key)?;
        validate_name(&input.name, "track name")?;
        validate_version(&input.version)?;
        let ingress = match (input.ingress, input.duration_seconds) {
            (None, None) => None,
            (None, Some(_)) => {
                return invalid("duration_seconds requires a range contract".to_owned());
            }
            (Some(table), duration) => {
                let duration_seconds = duration.unwrap_or(120);
                if !(10..=3600).contains(&duration_seconds) {
                    return invalid("duration_seconds must be between 10 and 3600".to_owned());
                }
                Some(RangeIngress {
                    policy: Ingress::parse(table)?,
                    duration_seconds,
                })
            }
        };
        let max_tasks = if ingress.is_some() {
            if source.len() > MAX_RANGE_BYTES {
                return invalid("range contract exceeds 64 KiB".to_owned());
            }
            MAX_RANGE_TASKS
        } else {
            crate::MAX_BUILDABLE_VERSIONS
        };
        if input.categories.is_empty() {
            return invalid("at least one category is required".to_owned());
        }
        let mut category_numbers = HashSet::new();
        let mut task_keys = HashSet::new();
        let mut tasks = Vec::new();
        for category in input.categories {
            if category.number == 0 || !category_numbers.insert(category.number) {
                return invalid(format!("invalid or duplicate category {}", category.number));
            }
            validate_name(&category.name, "category name")?;
            if ingress.is_some()
                && category
                    .category_key
                    .as_deref()
                    .is_some_and(|key| key != "http")
            {
                return invalid("the range supports only the http runtime category".to_owned());
            }
            if category.tasks.is_empty() {
                return invalid(format!("category {} has no tasks", category.number));
            }
            for item in category.tasks {
                if tasks.len() >= max_tasks {
                    return invalid(format!("contract exceeds {max_tasks} tasks"));
                }
                validate_task_key(&item.id)?;
                validate_name(&item.name, "task name")?;
                if !task_keys.insert(item.id.clone()) {
                    return invalid(format!("duplicate task id or alias '{}'", item.id));
                }
                if let Some(alias) = &item.alias {
                    if ingress.is_none() || !valid_selector(alias) {
                        return invalid(format!("invalid range alias for '{}'", item.id));
                    }
                    if !task_keys.insert(alias.clone()) {
                        return invalid(format!("duplicate task id or alias '{alias}'"));
                    }
                }
                if item.sandbox_limits.is_some() && item.backend != TaskBackend::Instance {
                    return invalid("sandbox_limits requires an instance task".to_owned());
                }
                let range = if ingress.is_some() {
                    Some(item.range_metadata()?)
                } else {
                    if item.runner_limits.is_some() {
                        return invalid("runner_limits requires a range contract".to_owned());
                    }
                    if item
                        .build
                        .as_ref()
                        .is_some_and(|build| build.inputs.is_some())
                    {
                        return invalid("build.inputs requires a range contract".to_owned());
                    }
                    None
                };
                let version = item.version.unwrap_or_else(|| input.version.clone());
                validate_version(&version)?;
                let stages = item
                    .stages
                    .into_iter()
                    .map(|stage| {
                        let source = match (stage.flag, stage.answer) {
                            (Some(flag), None) => match flag.kind() {
                                FlagKind::PureRandom => AnswerSource::PureRandom,
                            },
                            (None, Some(answer)) => match answer.kind {
                                BuilderAnswerKind::Builder => AnswerSource::Builder,
                            },
                            _ => {
                                return invalid(format!(
                                    "stage '{}' must declare exactly one flag or answer source",
                                    stage.id
                                ));
                            }
                        };
                        if stage.allow_generated_answer_reuse && source != AnswerSource::Builder {
                            return invalid(format!(
                                "stage '{}' may reuse answers only when built from the seed",
                                stage.id
                            ));
                        }
                        Ok(StageContract {
                            key: stage.id,
                            source,
                            weight: stage.weight.unwrap_or(1),
                        })
                    })
                    .collect::<Result<Vec<_>, ContractError>>()?;
                let build = item.build.map(BuildContract::from_input).transpose()?;
                let task = TaskContract {
                    key: item.id,
                    version,
                    range,
                    backend: item.backend,
                    service: item.service.map(|table| table.try_into()).transpose()?,
                    stages,
                    build,
                };
                task.validate()?;
                tasks.push(task);
            }
        }
        Ok(Self {
            track_key: input.track_key,
            version: input.version,
            ingress,
            tasks,
        })
    }

    pub fn track_key(&self) -> &str {
        &self.track_key
    }

    pub fn version(&self) -> &str {
        &self.version
    }

    pub fn task(&self, key: &str) -> Option<&TaskContract> {
        self.tasks.iter().find(|task| task.key == key)
    }

    pub fn tasks(&self) -> &[TaskContract] {
        &self.tasks
    }

    /// The complete range catalog, in declaration order. Source fingerprints
    /// and optional aliases are added when the worker snapshots the inputs.
    pub(crate) fn inventory(&self) -> Result<Value, ContractError> {
        let ingress = self.ingress.as_ref().ok_or_else(|| {
            ContractError::Invalid("range inventory requires [ingress]".to_owned())
        })?;
        let tasks = self
            .tasks
            .iter()
            .map(TaskContract::inventory_entry)
            .collect::<Result<Vec<_>, _>>()?;
        Ok(json!({
            "track_key": self.track_key,
            "version": self.version,
            "duration_seconds": ingress.duration_seconds,
            "ingress": ingress.policy,
            "tasks": tasks
        }))
    }

    pub fn is_range(&self) -> bool {
        self.ingress.is_some()
    }
}

impl TaskContract {
    pub(crate) fn range_inputs(&self) -> Option<&BTreeSet<String>> {
        self.range.as_ref().map(|range| &range.inputs)
    }

    // Selectors and evaluation limits are pinned by the release, independently
    // of the image the builder produces.
    pub(crate) fn add_release_metadata(&self, entry: &mut Value) {
        if let Some(range) = &self.range {
            if let Some(alias) = &range.alias {
                entry["alias"] = json!(alias);
            }
            if let Some(limits) = &range.runner_limits {
                entry["runner_limits"] = json!(limits);
            }
        }
    }

    fn inventory_entry(&self) -> Result<Value, ContractError> {
        let range = self.range.as_ref().ok_or_else(|| {
            ContractError::Invalid(format!("missing range metadata for '{}'", self.key))
        })?;
        let stages: Vec<_> = self
            .stages
            .iter()
            .map(|stage| {
                json!({
                    "id": stage.key, "weight": stage.weight, "required": true,
                    "flag": { "kind": "pure_random" }
                })
            })
            .collect();
        let mut entry = json!({
            "key": self.key, "version": self.version, "points": range.points, "stages": stages
        });
        if let Some(service) = &self.service {
            entry["service"] = json!(service);
        }
        if let Some(limits) = range.sandbox_limits {
            entry["sandbox_limits"] = json!(limits);
        }
        Ok(entry)
    }

    pub fn key(&self) -> &str {
        &self.key
    }
    pub fn version(&self) -> &str {
        &self.version
    }
    pub fn backend(&self) -> TaskBackend {
        self.backend
    }
    pub fn stages(&self) -> &[StageContract] {
        &self.stages
    }
    pub fn build(&self) -> Option<&BuildContract> {
        self.build.as_ref()
    }

    fn validate(&self) -> Result<(), ContractError> {
        if self.service.is_some() && self.backend != TaskBackend::Instance {
            return invalid(format!(
                "only instance tasks can declare a service: '{}'",
                self.key
            ));
        }
        if self.stages.len() > MAX_STAGES {
            return invalid(format!("task '{}' exceeds {MAX_STAGES} stages", self.key));
        }
        let mut stage_keys = HashSet::new();
        for stage in &self.stages {
            if !valid_output_key(&stage.key) {
                return invalid(format!("invalid stage id '{}'", stage.key));
            }
            if !stage_keys.insert(&stage.key) {
                return invalid(format!(
                    "task '{}' has duplicate stage '{}'",
                    self.key, stage.key
                ));
            }
        }
        match (self.backend, &self.build) {
            (TaskBackend::Static, None) if self.stages.is_empty() => Ok(()),
            (TaskBackend::Static, _) => invalid(format!(
                "static task '{}' must not declare a build or generated stages",
                self.key
            )),
            (TaskBackend::Artifact | TaskBackend::Instance, None) => {
                invalid(format!("task '{}' requires a build", self.key))
            }
            (backend, Some(build)) => build.validate(&self.key, backend),
        }
    }
}

impl StageContract {
    pub fn key(&self) -> &str {
        &self.key
    }
    pub fn source(&self) -> AnswerSource {
        self.source
    }
}

impl BuildContract {
    fn from_input(input: BuildInput) -> Result<Self, ContractError> {
        let outputs = input
            .output
            .into_iter()
            .map(OutputContract::from_input)
            .collect::<Result<Vec<_>, _>>()?;
        Ok(Self {
            directory: input.directory,
            builder: input.builder,
            parameters: input.parameters,
            outputs,
        })
    }

    pub fn directory(&self) -> &str {
        &self.directory
    }
    pub fn builder(&self) -> &Builder {
        &self.builder
    }
    pub fn parameters(&self) -> &BTreeMap<String, String> {
        &self.parameters
    }
    pub fn outputs(&self) -> &[OutputContract] {
        &self.outputs
    }

    fn validate(&self, task: &str, backend: TaskBackend) -> Result<(), ContractError> {
        if self.outputs.len() > MAX_OUTPUTS {
            return invalid(format!("task '{task}' exceeds {MAX_OUTPUTS} outputs"));
        }
        validate_relative_path(&self.directory, "build directory")?;
        match &self.builder {
            Builder::Shell(shell) => {
                validate_relative_path(shell.entrypoint(), "shell entrypoint")?
            }
        }
        for (key, value) in &self.parameters {
            if key.is_empty()
                || key.len() > 64
                || !key.as_bytes()[0].is_ascii_uppercase()
                || !key
                    .bytes()
                    .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit() || byte == b'_')
                || value.len() > 512
                || value.chars().any(char::is_control)
            {
                return invalid(format!("task '{task}' has an invalid build parameter"));
            }
        }
        let mut output_keys = HashSet::new();
        let mut download_names = HashSet::new();
        let mut output_paths = HashSet::new();
        let mut instance_count = 0;
        let mut download_count = 0;
        for output in &self.outputs {
            validate_relative_path(output.path(), "output path")?;
            if !output_paths.insert(output.path()) {
                return invalid(format!(
                    "task '{task}' has duplicate output path '{}'",
                    output.path()
                ));
            }
            if let Some(key) = output.key() {
                if !valid_output_key(key) {
                    return invalid(format!("invalid output key '{key}'"));
                }
                if !output_keys.insert(key) {
                    return invalid(format!("task '{task}' has duplicate output key '{key}'"));
                }
            }
            match output {
                OutputContract::Resource {
                    name, media_type, ..
                } => {
                    if !valid_download_name(name) {
                        return invalid(format!("invalid download name '{name}'"));
                    }
                    if !download_names.insert(name) {
                        return invalid(format!(
                            "task '{task}' has duplicate download name '{name}'"
                        ));
                    }
                    if !valid_media_type(media_type) {
                        return invalid(format!("invalid download media type '{media_type}'"));
                    }
                    download_count += 1;
                }
                OutputContract::Instance { .. } => instance_count += 1,
                OutputContract::Readme { .. }
                | OutputContract::Meta { .. }
                | OutputContract::Internal { .. } => {}
            }
        }
        if download_count > MAX_DOWNLOAD_OUTPUTS {
            return invalid(format!("task '{task}' exceeds the download count limit"));
        }
        if (backend == TaskBackend::Instance && instance_count != 1)
            || (backend != TaskBackend::Instance && instance_count != 0)
        {
            return invalid(format!("task '{task}' has an invalid instance output"));
        }
        if backend == TaskBackend::Artifact && download_count == 0 {
            return invalid(format!("artifact task '{task}' requires a resource output"));
        }
        Ok(())
    }
}

impl OutputContract {
    fn from_input(input: OutputInput) -> Result<Self, ContractError> {
        let OutputInput {
            kind,
            key,
            name,
            media_type,
        } = input;
        match kind {
            OutputKind::Resource(path) => {
                let name = name.unwrap_or_else(|| {
                    Path::new(&path)
                        .file_name()
                        .unwrap_or_default()
                        .to_string_lossy()
                        .into_owned()
                });
                Ok(Self::Resource {
                    key: required_key(key, "resource")?,
                    path,
                    name,
                    media_type: media_type.unwrap_or_else(|| "application/octet-stream".to_owned()),
                })
            }
            OutputKind::Readme(path) => {
                reject_download_metadata(&name, &media_type)?;
                Ok(Self::Readme {
                    key: required_key(key, "readme")?,
                    path,
                })
            }
            OutputKind::Meta(path) => {
                reject_download_metadata(&name, &media_type)?;
                Ok(Self::Meta {
                    key: required_key(key, "meta")?,
                    path,
                })
            }
            OutputKind::Instance(path) => {
                reject_download_metadata(&name, &media_type)?;
                if key.is_some() {
                    return invalid("instance and internal outputs must not set key".to_owned());
                }
                Ok(Self::Instance { path })
            }
            OutputKind::Internal(path) => {
                reject_download_metadata(&name, &media_type)?;
                if key.is_some() {
                    return invalid("instance and internal outputs must not set key".to_owned());
                }
                Ok(Self::Internal { path })
            }
        }
    }
}

fn required_key(key: Option<String>, kind: &str) -> Result<String, ContractError> {
    key.ok_or_else(|| ContractError::Invalid(format!("{kind} output requires a key")))
}

fn reject_download_metadata(
    name: &Option<String>,
    media_type: &Option<String>,
) -> Result<(), ContractError> {
    if name.is_some() || media_type.is_some() {
        return invalid("only resource outputs may set name or media_type".to_owned());
    }
    Ok(())
}

fn validate_task_key(value: &str) -> Result<(), ContractError> {
    if value.len() < 3 || !value.as_bytes()[0].is_ascii_lowercase() || !valid_selector(value) {
        return invalid(format!("invalid task id '{value}'"));
    }
    Ok(())
}

fn valid_selector(value: &str) -> bool {
    (1..=128).contains(&value.len())
        && value.bytes().all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'_')
        })
}

fn validate_track_key(value: &str) -> Result<(), ContractError> {
    if !(3..=64).contains(&value.len())
        || !value.as_bytes()[0].is_ascii_lowercase()
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
    {
        return invalid(format!("invalid track_key '{value}'"));
    }
    Ok(())
}

fn validate_relative_path(value: &str, label: &str) -> Result<(), ContractError> {
    let path = Path::new(value);
    if value.is_empty()
        || value.len() > 1024
        || value.contains('\\')
        || value.chars().any(char::is_control)
        || path
            .components()
            .any(|part| !matches!(part, Component::Normal(_)))
    {
        return invalid(format!("invalid relative {label} '{value}'"));
    }
    Ok(())
}

fn validate_range_path(value: &str, label: &str) -> Result<(), ContractError> {
    validate_relative_path(value, label)?;
    // Path::components normalizes empty segments and interior "." segments.
    // Range inputs must have one spelling for both hashing and materialization.
    if value.contains(['*', '?', '[', ']', '{', '}', ':'])
        || value
            .split('/')
            .any(|part| matches!(part, "" | ".") || part.len() > 255)
    {
        return invalid(format!("invalid range {label} '{value}'"));
    }
    Ok(())
}

fn validate_name(value: &str, label: &str) -> Result<(), ContractError> {
    if value.is_empty()
        || value.trim() != value
        || value.len() > 255
        || value.chars().any(char::is_control)
    {
        return invalid(format!("invalid {label}"));
    }
    Ok(())
}

fn validate_version(value: &str) -> Result<(), ContractError> {
    if !valid_semver(value) {
        return invalid(format!("invalid task version '{value}'"));
    }
    Ok(())
}

/// Mirrors `private.valid_task_semver`: plain MAJOR.MINOR.PATCH.
fn valid_semver(value: &str) -> bool {
    let parts: Vec<&str> = value.split('.').collect();
    (5..=255).contains(&value.len())
        && parts.len() == 3
        && parts.iter().all(|part| {
            !part.is_empty()
                && (*part == "0" || !part.starts_with('0'))
                && part.bytes().all(|byte| byte.is_ascii_digit())
        })
}

fn invalid<T>(message: String) -> Result<T, ContractError> {
    Err(ContractError::Invalid(message))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    const VALID: &str = r#"
schema_version = 3
track_key = "test-course"
name = "Track"
version = "1.0.0"
[[categories]]
number = 1
name = "Week 1"
[[categories.tasks]]
id = "download-task"
name = "Download task"
backend = "artifact"
stages = [{ id = "answer", flag = { kind = "pure_random" } }]
[categories.tasks.build]
directory = "tasks/download"
builder = { shell = {} }
[[categories.tasks.build.output]]
key = "binary"
kind = { resource = "task.bin" }
"#;

    pub(crate) const RANGE: &str = r#"
schema_version = 3
track_key = "test-range"
name = "Range"
version = "1.2.3"
[ingress]
ticket_ttl_seconds = 120
max_concurrent_sessions = 4
bucket_capacity = 20
[[categories]]
number = 1
name = "Workflows"
"#;

    pub(crate) const INSTANCE: &str = r#"
[[categories.tasks]]
id = "task-one"
alias = "first"
name = "First"
backend = "instance"
points = 37
stages = [
    { id = "flag", weight = 1, required = true, flag = { kind = "pure_random" } },
    { id = "bonus", weight = 2, required = true, flag = { kind = "pure_random" } }
]
[categories.tasks.build]
directory = "private/tasks"
builder = { shell = {} }
parameters = { INPUT = "private/file" }
[[categories.tasks.build.output]]
kind = { instance = "image-id.txt" }
"#;

    #[test]
    fn range_inputs_are_explicit_unique_relative_files() {
        let add_inputs = |task: &str, inputs: &str| {
            task.replace("builder =", &format!("inputs = {inputs}\nbuilder ="))
        };
        assert!(TaskBuildContract::parse(&add_inputs(VALID, "[]")).is_err());
        let range = format!("{RANGE}{INSTANCE}");
        for inputs in [
            r#"["file", "file"]"#,
            r#"["entrypoint.sh"]"#,
            r#"["../file"]"#,
            r#"["/file"]"#,
            r#"["C:/file"]"#,
            r#"['dir\file']"#,
            r#"["./file"]"#,
            r#"["dir/./file"]"#,
            r#"["dir//file"]"#,
            r#"["dir/"]"#,
            r#"["dir/*"]"#,
            r#"["dir/?"]"#,
            r#"["dir/[abc]"]"#,
            r#"[""]"#,
        ] {
            assert!(
                TaskBuildContract::parse(&add_inputs(&range, inputs)).is_err(),
                "{inputs}"
            );
        }
        assert!(
            TaskBuildContract::parse(&range.replace("private/tasks", "private//tasks")).is_err()
        );
        assert!(
            TaskBuildContract::parse(
                &range.replace("shell = {}", "shell = { entrypoint = \"*.sh\" }")
            )
            .is_err()
        );
        let parsed =
            TaskBuildContract::parse(&add_inputs(&range, r#"["src/file", "data"]"#)).unwrap();
        assert_eq!(
            parsed.tasks()[0].range_inputs().unwrap(),
            &BTreeSet::from(["entrypoint.sh".into(), "data".into(), "src/file".into()])
        );
        assert!(!parsed.inventory().unwrap().to_string().contains("src/file"));
    }

    #[test]
    fn inventory_preserves_versions_and_scores_and_omits_build_inputs() {
        let second = INSTANCE.replace("task-one", "task-two").replace(
            "alias = \"first\"",
            "alias = \"second\"\nversion = \"2.0.0\"",
        );
        let contract = TaskBuildContract::parse(&format!("{RANGE}{INSTANCE}{second}")).unwrap();
        let all = contract.inventory().unwrap();
        let stages = json!([
            {"id":"flag", "weight":1, "required":true, "flag":{"kind":"pure_random"}},
            {"id":"bonus", "weight":2, "required":true, "flag":{"kind":"pure_random"}}
        ]);
        assert_eq!(
            all,
            json!({
                "track_key": "test-range",
                "version": "1.2.3",
                "duration_seconds": 120,
                "ingress": {
                    "ticket_ttl_seconds": 120,
                    "rate_limit_enabled": true,
                    "max_concurrent_sessions": 4,
                    "bucket_capacity": 20,
                    "refill_tokens": 60,
                    "refill_period_seconds": 60,
                    "rolling_hour_limit": 1000,
                    "cooldown_initial_seconds": 5,
                    "cooldown_second_seconds": 15,
                    "cooldown_max_seconds": 60,
                    "strike_decay_seconds": 300
                },
                "tasks": [
                    {"key":"task-one", "version":"1.2.3", "points":37, "stages":stages},
                    {"key":"task-two", "version":"2.0.0", "points":37, "stages":stages},
                ]
            })
        );
        assert!(contract.task("first").is_none());
    }

    #[test]
    fn range_validates_every_task() {
        let category = RANGE.replace("number = 1", "number = 1\ncategory_key = \"unsupported\"");
        assert!(TaskBuildContract::parse(&format!("{category}{INSTANCE}")).is_err());
        let second = INSTANCE
            .replace("task-one", "task-two")
            .replace("first", "second");
        for (from, to) in [
            ("task-two", "task-one"),
            ("task-two", "first"),
            ("second", "first"),
            ("second", "task-one"),
            ("second", "task-two"),
            ("second", "bad/alias"),
            ("second", ""),
            ("points = 37", "version = \"02.0.0\"\npoints = 37"),
            (
                "points = 37",
                "points = 37\nrequired_capabilities = [\"feature\"]",
            ),
            (
                "points = 37",
                "points = 37\nrequired_labels = { zone = \"a\" }",
            ),
            ("points = 37", ""),
            ("points = 37", "points = \"1/2\""),
            ("points = 37", "points = true"),
            ("points = 37", "points = 0"),
            ("points = 37", "points = 1000001"),
            ("weight = 2, ", ""),
            ("weight = 2", "weight = 0"),
            ("weight = 2", "weight = 1000001"),
            ("required = true, ", ""),
            ("required = true", "required = false"),
            ("bonus", "flag"),
            (
                "flag = { kind = \"pure_random\" }",
                "answer = { kind = \"builder\" }",
            ),
            ("private/file", "two words"),
            ("private/file", ""),
            ("backend = \"instance\"", "backend = \"artifact\""),
        ] {
            let invalid = second.replace(from, to);
            assert_ne!(second, invalid);
            assert!(
                TaskBuildContract::parse(&format!("{RANGE}{INSTANCE}{invalid}")).is_err(),
                "{from} -> {to}"
            );
        }
        let extra = "[[categories.tasks.build.output]]\nkind = { internal = \"file\" }";
        assert!(TaskBuildContract::parse(&format!("{RANGE}{INSTANCE}{extra}")).is_err());
        let (before, tail) = INSTANCE.split_once("stages = ").unwrap();
        let (_, build) = tail.split_once("[categories.tasks.build]").unwrap();
        assert!(
            TaskBuildContract::parse(&format!(
                "{RANGE}{before}stages = []\n[categories.tasks.build]{build}"
            ))
            .is_err()
        );
    }

    #[test]
    fn duration_is_bounded_and_range_only() {
        assert!(TaskBuildContract::parse(&format!("duration_seconds = 120\n{VALID}")).is_err());
        let range = format!("{RANGE}{INSTANCE}");
        let parsed = TaskBuildContract::parse(&range).unwrap();
        assert_eq!(parsed.inventory().unwrap()["duration_seconds"], 120);
        for duration in ["9", "3601", "true", "\"40\"", "40.0"] {
            assert!(
                TaskBuildContract::parse(&format!("duration_seconds = {duration}\n{range}"))
                    .is_err()
            );
        }
        for duration in [10, 40, 3600] {
            let parsed =
                TaskBuildContract::parse(&format!("duration_seconds = {duration}\n{range}"))
                    .unwrap();
            assert_eq!(parsed.inventory().unwrap()["duration_seconds"], duration);
        }
    }

    #[test]
    fn ingress_uses_defaults_and_validates_limits() {
        let defaults = TaskBuildContract::parse(
            &(RANGE
                .replace("max_concurrent_sessions = 4\n", "")
                .replace("bucket_capacity = 20", "")
                + INSTANCE),
        )
        .unwrap()
        .inventory()
        .unwrap();
        assert_eq!(
            defaults["ingress"],
            json!({
                "ticket_ttl_seconds": 120,
                "rate_limit_enabled": true,
                "max_concurrent_sessions": 8,
                "bucket_capacity": 60,
                "refill_tokens": 60,
                "refill_period_seconds": 60,
                "rolling_hour_limit": 1000,
                "cooldown_initial_seconds": 5,
                "cooldown_second_seconds": 15,
                "cooldown_max_seconds": 60,
                "strike_decay_seconds": 300
            })
        );
        let base = RANGE
            .replace("ticket_ttl_seconds = 120\n", "")
            .replace("max_concurrent_sessions = 4\n", "")
            .replace("bucket_capacity = 20", "");
        let with_ingress = |fields: &[(&str, &str)]| {
            let lines = fields
                .iter()
                .map(|(field, value)| format!("{field} = {value}"))
                .collect::<Vec<_>>()
                .join("\n");
            format!(
                "{}{INSTANCE}",
                base.replace("[[categories]]", &format!("{lines}\n[[categories]]"))
            )
        };
        for value in ["1", "3600", "0", "3601", "-1", "true", "\"1\"", "1.0"] {
            let expected = value == "1" || value == "3600";
            assert_eq!(
                TaskBuildContract::parse(&with_ingress(&[("ticket_ttl_seconds", value)])).is_ok(),
                expected,
                "ticket_ttl_seconds = {value}"
            );
        }
        assert!(TaskBuildContract::parse(&with_ingress(&[])).is_err());
        for (field, min, max) in [
            ("max_concurrent_sessions", 1u32, 16u32),
            ("bucket_capacity", 1u32, 60u32),
            ("refill_tokens", 1u32, 60u32),
            ("refill_period_seconds", 1u32, 3600u32),
            ("rolling_hour_limit", 1u32, 1000u32),
            ("strike_decay_seconds", 60u32, 86400u32),
        ] {
            for value in [
                min.to_string(),
                max.to_string(),
                (min.saturating_sub(1)).to_string(),
                (max + 1).to_string(),
                "-1".to_owned(),
                "true".to_owned(),
                "\"1\"".to_owned(),
                "1.0".to_owned(),
            ] {
                let expected = value == min.to_string() || value == max.to_string();
                assert_eq!(
                    TaskBuildContract::parse(&with_ingress(&[
                        ("ticket_ttl_seconds", "120"),
                        (field, &value),
                    ]))
                    .is_ok(),
                    expected,
                    "{field} = {value}"
                );
            }
        }
        for value in ["true", "false"] {
            assert!(
                TaskBuildContract::parse(&with_ingress(&[
                    ("ticket_ttl_seconds", "120"),
                    ("rate_limit_enabled", value),
                ]))
                .is_ok()
            );
        }
        assert!(
            TaskBuildContract::parse(&with_ingress(&[
                ("ticket_ttl_seconds", "120"),
                ("rate_limit_enabled", "1"),
            ]))
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&with_ingress(&[
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "1"),
                ("cooldown_second_seconds", "1"),
                ("cooldown_max_seconds", "1"),
            ]))
            .is_ok()
        );
        assert!(
            TaskBuildContract::parse(&with_ingress(&[
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "3600"),
                ("cooldown_second_seconds", "3600"),
                ("cooldown_max_seconds", "3600"),
            ]))
            .is_ok()
        );
        for fields in [
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "0"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "3601"),
                ("cooldown_second_seconds", "3601"),
                ("cooldown_max_seconds", "3601"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "20"),
                ("cooldown_second_seconds", "15"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_second_seconds", "4"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_initial_seconds", "20"),
                ("cooldown_second_seconds", "20"),
                ("cooldown_max_seconds", "19"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_max_seconds", "14"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_second_seconds", "7200"),
                ("cooldown_max_seconds", "7200"),
            ],
            vec![
                ("ticket_ttl_seconds", "120"),
                ("cooldown_max_seconds", "86400"),
            ],
        ] {
            let expected = fields.iter().any(|(field, value)| {
                *field == "cooldown_second_seconds" && *value == "7200"
                    || *field == "cooldown_max_seconds" && *value == "86400"
            });
            assert_eq!(
                TaskBuildContract::parse(&with_ingress(&fields)).is_ok(),
                expected
            );
        }
        assert!(
            TaskBuildContract::parse(
                &(RANGE.replace("bucket_capacity = 20", "bucket_capacity = 20\nextra = true")
                    + INSTANCE)
            )
            .is_err()
        );
    }

    #[test]
    fn range_bounds_are_independent_of_teaching_contracts() {
        let mut source = RANGE.to_owned();
        for index in 0..MAX_RANGE_TASKS {
            source.push_str(
                &INSTANCE
                    .replace("one", &index.to_string())
                    .replace("alias = \"first\"", ""),
            );
        }
        assert!(TaskBuildContract::parse(&(source.clone() + INSTANCE)).is_err());
        source.push_str(&" ".repeat(MAX_RANGE_BYTES - source.len()));
        assert_eq!(
            TaskBuildContract::parse(&source).unwrap().tasks().len(),
            MAX_RANGE_TASKS
        );
        assert!(TaskBuildContract::parse(&(source + " ")).is_err());
        let teaching =
            VALID.replace("stages =", "points = \"1/2\"\nstages =") + &" ".repeat(MAX_RANGE_BYTES);
        assert!(
            TaskBuildContract::parse(&teaching)
                .unwrap()
                .inventory()
                .is_err()
        );
    }

    /// The published track contract kept beside its instructions. It is read
    /// at test time because it lives outside this crate's packaged source.
    pub(crate) fn repository_track_contract() -> TaskBuildContract {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../tracks/software-hardware-security/track.toml"
        );
        TaskBuildContract::parse(&std::fs::read_to_string(path).unwrap()).unwrap()
    }

    /// Tests never copy values the track contract carries. This snapshot is
    /// the one place they are recorded, so every contract change shows up as
    /// a reviewed snapshot diff (`INSTA_UPDATE=always` or the `.snap.new` file).
    #[test]
    fn repository_track_contract_snapshot() {
        insta::assert_debug_snapshot!(repository_track_contract());
    }

    #[test]
    fn track_shape_accepts_artifact_instance_and_static() {
        let input = format!(
            "{VALID}\n[[categories.tasks]]\nid = \"instance-task\"\nname = \"Instance\"\nbackend = \"instance\"\n[categories.tasks.build]\ndirectory = \"tasks/instance\"\nbuilder = {{ shell = {{ entrypoint = \"setup.sh\" }} }}\n[[categories.tasks.build.output]]\nkind = {{ instance = \"image.txt\" }}\n[[categories.tasks]]\nid = \"static-task\"\nname = \"Static\"\nbackend = \"static\"\n"
        );
        let contract = TaskBuildContract::parse(&input).unwrap();
        assert_eq!(contract.track_key(), "test-course");
        assert_eq!(contract.tasks().len(), 3);
        assert_eq!(
            contract.task("instance-task").unwrap().backend(),
            TaskBackend::Instance
        );
        assert!(contract.task("static-task").unwrap().build().is_none());
    }

    #[test]
    fn rejects_backend_and_output_mismatch() {
        assert!(
            TaskBuildContract::parse(
                &VALID.replace("backend = \"artifact\"", "backend = \"instance\"")
            )
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "kind = { resource = \"task.bin\" }",
                "kind = { instance = \"image.txt\" }"
            ))
            .is_err()
        );
    }

    #[test]
    fn rejects_unknown_fields_traversal_and_duplicate_keys() {
        assert!(
            TaskBuildContract::parse(
                &VALID.replace("name = \"Track\"", "name = \"Track\"\nunknown = true")
            )
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "directory = \"tasks/download\"",
                "directory = \"../download\""
            ))
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace("key = \"binary\"", "key = \"../binary\""))
                .is_err()
        );
        assert!(
            TaskBuildContract::parse(
                &VALID.replace("kind = \"pure_random\"", "kind = \"unknown\"")
            )
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "kind = \"pure_random\"",
                "kind = \"pure_random\", length = 32"
            ))
            .is_err()
        );
        let duplicate = format!(
            "{VALID}\n[[categories.tasks.build.output]]\nkey = \"binary\"\nkind = {{ resource = \"other.bin\" }}\n"
        );
        assert!(TaskBuildContract::parse(&duplicate).is_err());
    }

    #[test]
    fn builder_answers_require_one_source_and_reuse_is_explicit() {
        let builder = VALID.replace(
            "flag = { kind = \"pure_random\" }",
            "answer = { kind = \"builder\" }, allow_generated_answer_reuse = true",
        );
        let parsed = TaskBuildContract::parse(&builder).unwrap();
        let stage = &parsed.task("download-task").unwrap().stages()[0];
        assert_eq!(stage.source(), AnswerSource::Builder);
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "flag = { kind = \"pure_random\" }, allow_generated_answer_reuse = true"
            ))
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "answer = { kind = \"builder\" }, flag = { kind = \"pure_random\" }"
            ))
            .is_err()
        );
        assert!(
            TaskBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "answer = { kind = \"unknown\" }"
            ))
            .is_err()
        );
    }

    #[test]
    fn requires_database_shaped_track_key() {
        assert!(
            TaskBuildContract::parse(&VALID.replace("track_key = \"test-course\"\n", "")).is_err()
        );
        for invalid_key in ["ab", "Test-course", "test_track", "test-course-é"] {
            assert!(
                TaskBuildContract::parse(&VALID.replace(
                    "track_key = \"test-course\"",
                    &format!("track_key = \"{invalid_key}\"")
                ))
                .is_err()
            );
        }
    }
}
