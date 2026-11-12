//! Worker-side view of the shared assignment publication contract.
//!
//! The publisher treats this TOML as the source of truth for points, categories
//! and submission policy and stores the published version in PostgreSQL. This
//! worker consumes build entrypoints, generated flags and outputs, while
//! explicitly accepting the publisher-owned metadata it does not use.

use crate::MAX_DOWNLOAD_OUTPUTS;
use crate::download::{valid_download_name, valid_media_type, valid_output_key};
use serde::Deserialize;
use std::collections::{BTreeMap, HashSet};
use std::path::{Component, Path};
use thiserror::Error;

const MAX_ASSIGNMENTS: usize = 256;
const MAX_STAGES: usize = 64;
const MAX_OUTPUTS: usize = 64;

#[derive(Debug, Error)]
pub enum ContractError {
    #[error("invalid assignment contract TOML: {0}")]
    Toml(#[from] toml::de::Error),
    #[error("invalid assignment contract: {0}")]
    Invalid(String),
}

#[derive(Clone, Debug)]
pub struct AssignmentBuildContract {
    course_definition_key: String,
    version: String,
    assignments: Vec<AssignmentContract>,
}

#[derive(Clone, Debug)]
pub struct AssignmentContract {
    key: String,
    version: String,
    backend: AssignmentBackend,
    stages: Vec<StageContract>,
    build: Option<BuildContract>,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum AssignmentBackend {
    Static,
    Artifact,
    Instance,
}

impl AssignmentBackend {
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
    course_definition_key: String,
    name: String,
    version: String,
    categories: Vec<CategoryInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CategoryInput {
    number: u32,
    name: String,
    // Used by the publisher to group assignments; optional for older worker
    // contracts that predate publication grouping.
    #[serde(rename = "group_key")]
    _group_key: Option<String>,
    assignments: Vec<AssignmentInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AssignmentInput {
    id: String,
    name: String,
    version: Option<String>,
    backend: AssignmentBackend,
    // Publication metadata is validated by the publisher. Keep these fields
    // explicit so genuinely unknown contract keys still fail closed here.
    #[serde(rename = "points")]
    _points: Option<toml::Value>,
    #[serde(default)]
    #[serde(rename = "required_capabilities")]
    _required_capabilities: Vec<String>,
    #[serde(default)]
    #[serde(rename = "required_labels")]
    _required_labels: BTreeMap<String, String>,
    #[serde(default)]
    stages: Vec<StageInput>,
    build: Option<BuildInput>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StageInput {
    id: String,
    #[serde(default = "default_stage_weight")]
    #[serde(rename = "weight")]
    _weight: u32,
    #[serde(default = "default_stage_required")]
    #[serde(rename = "required")]
    _required: bool,
    flag: Option<FlagContract>,
    answer: Option<BuilderAnswerContract>,
    #[serde(default)]
    allow_generated_answer_reuse: bool,
}

fn default_stage_weight() -> u32 {
    1
}

fn default_stage_required() -> bool {
    true
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BuildInput {
    directory: String,
    builder: Builder,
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

impl AssignmentBuildContract {
    pub fn parse(source: &str) -> Result<Self, ContractError> {
        let input: ContractInput = toml::from_str(source)?;
        if input.schema_version != 2 {
            return invalid(format!(
                "unsupported schema_version {}; expected 2",
                input.schema_version
            ));
        }
        validate_course_definition_key(&input.course_definition_key)?;
        validate_name(&input.name, "course name")?;
        validate_version(&input.version)?;
        if input.categories.is_empty() {
            return invalid("at least one category is required".to_owned());
        }
        let mut category_numbers = HashSet::new();
        let mut assignment_keys = HashSet::new();
        let mut assignments = Vec::new();
        for category in input.categories {
            if category.number == 0 || !category_numbers.insert(category.number) {
                return invalid(format!("invalid or duplicate category {}", category.number));
            }
            validate_name(&category.name, "category name")?;
            if category.assignments.is_empty() {
                return invalid(format!("category {} has no assignments", category.number));
            }
            for item in category.assignments {
                if assignments.len() >= MAX_ASSIGNMENTS {
                    return invalid(format!("contract exceeds {MAX_ASSIGNMENTS} assignments"));
                }
                validate_assignment_key(&item.id)?;
                validate_name(&item.name, "assignment name")?;
                if !assignment_keys.insert(item.id.clone()) {
                    return invalid(format!("duplicate assignment id '{}'", item.id));
                }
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
                        })
                    })
                    .collect::<Result<Vec<_>, ContractError>>()?;
                let build = item.build.map(BuildContract::from_input).transpose()?;
                let assignment = AssignmentContract {
                    key: item.id,
                    version,
                    backend: item.backend,
                    stages,
                    build,
                };
                assignment.validate()?;
                assignments.push(assignment);
            }
        }
        Ok(Self {
            course_definition_key: input.course_definition_key,
            version: input.version,
            assignments,
        })
    }

    pub fn course_definition_key(&self) -> &str {
        &self.course_definition_key
    }

    pub fn version(&self) -> &str {
        &self.version
    }

    pub fn assignment(&self, key: &str) -> Option<&AssignmentContract> {
        self.assignments
            .iter()
            .find(|assignment| assignment.key == key)
    }

    pub fn assignments(&self) -> &[AssignmentContract] {
        &self.assignments
    }
}

impl AssignmentContract {
    pub fn key(&self) -> &str {
        &self.key
    }
    pub fn version(&self) -> &str {
        &self.version
    }
    pub fn backend(&self) -> AssignmentBackend {
        self.backend
    }
    pub fn stages(&self) -> &[StageContract] {
        &self.stages
    }
    pub fn build(&self) -> Option<&BuildContract> {
        self.build.as_ref()
    }

    fn validate(&self) -> Result<(), ContractError> {
        if self.stages.len() > MAX_STAGES {
            return invalid(format!(
                "assignment '{}' exceeds {MAX_STAGES} stages",
                self.key
            ));
        }
        let mut stage_keys = HashSet::new();
        for stage in &self.stages {
            if !valid_output_key(&stage.key) {
                return invalid(format!("invalid stage id '{}'", stage.key));
            }
            if !stage_keys.insert(&stage.key) {
                return invalid(format!(
                    "assignment '{}' has duplicate stage '{}'",
                    self.key, stage.key
                ));
            }
        }
        match (self.backend, &self.build) {
            (AssignmentBackend::Static, None) if self.stages.is_empty() => Ok(()),
            (AssignmentBackend::Static, _) => invalid(format!(
                "static assignment '{}' must not declare a build or generated stages",
                self.key
            )),
            (AssignmentBackend::Artifact | AssignmentBackend::Instance, None) => {
                invalid(format!("assignment '{}' requires a build", self.key))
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

    fn validate(&self, assignment: &str, backend: AssignmentBackend) -> Result<(), ContractError> {
        if self.outputs.len() > MAX_OUTPUTS {
            return invalid(format!(
                "assignment '{assignment}' exceeds {MAX_OUTPUTS} outputs"
            ));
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
                return invalid(format!(
                    "assignment '{assignment}' has an invalid build parameter"
                ));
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
                    "assignment '{assignment}' has duplicate output path '{}'",
                    output.path()
                ));
            }
            if let Some(key) = output.key() {
                if !valid_output_key(key) {
                    return invalid(format!("invalid output key '{key}'"));
                }
                if !output_keys.insert(key) {
                    return invalid(format!(
                        "assignment '{assignment}' has duplicate output key '{key}'"
                    ));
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
                            "assignment '{assignment}' has duplicate download name '{name}'"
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
            return invalid(format!(
                "assignment '{assignment}' exceeds the download count limit"
            ));
        }
        if (backend == AssignmentBackend::Instance && instance_count != 1)
            || (backend != AssignmentBackend::Instance && instance_count != 0)
        {
            return invalid(format!(
                "assignment '{assignment}' has an invalid instance output"
            ));
        }
        if backend == AssignmentBackend::Artifact && download_count == 0 {
            return invalid(format!(
                "artifact assignment '{assignment}' requires a resource output"
            ));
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

fn validate_assignment_key(value: &str) -> Result<(), ContractError> {
    if !(3..=128).contains(&value.len())
        || !value.as_bytes()[0].is_ascii_lowercase()
        || !value.bytes().all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-' || byte == b'_'
        })
    {
        return invalid(format!("invalid assignment id '{value}'"));
    }
    Ok(())
}

fn validate_course_definition_key(value: &str) -> Result<(), ContractError> {
    if !(3..=64).contains(&value.len())
        || !value.as_bytes()[0].is_ascii_lowercase()
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
    {
        return invalid(format!("invalid course_definition_key '{value}'"));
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
        return invalid(format!("invalid assignment version '{value}'"));
    }
    Ok(())
}

fn valid_semver(value: &str) -> bool {
    if !(5..=255).contains(&value.len()) || value.trim() != value {
        return false;
    }
    let (without_build, build) = value
        .split_once('+')
        .map_or((value, None), |(left, right)| (left, Some(right)));
    let (core, prerelease) = without_build
        .split_once('-')
        .map_or((without_build, None), |(left, right)| (left, Some(right)));
    let mut parts = core.split('.');
    if !matches!((parts.next(), parts.next(), parts.next(), parts.next()),
        (Some(major), Some(minor), Some(patch), None)
        if [major, minor, patch].into_iter().all(|part| !part.is_empty()
            && (part == "0" || !part.starts_with('0'))
            && part.bytes().all(|byte| byte.is_ascii_digit())))
    {
        return false;
    }
    [prerelease, build].into_iter().flatten().all(|suffix| {
        !suffix.is_empty()
            && suffix.split('.').all(|part| {
                !part.is_empty()
                    && part
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            })
    })
}

fn invalid<T>(message: String) -> Result<T, ContractError> {
    Err(ContractError::Invalid(message))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    const VALID: &str = r#"
schema_version = 2
course_definition_key = "test-course"
name = "Course"
version = "1.0.0"
[[categories]]
number = 1
name = "Week 1"
[[categories.assignments]]
id = "download-task"
name = "Download task"
backend = "artifact"
stages = [{ id = "answer", flag = { kind = "pure_random" } }]
[categories.assignments.build]
directory = "assignments/download"
builder = { shell = {} }
[[categories.assignments.build.output]]
key = "binary"
kind = { resource = "task.bin" }
"#;

    /// The published course contract kept beside its instructions. It is read
    /// at test time because it lives outside this crate's packaged source.
    pub(crate) fn repository_course_contract() -> AssignmentBuildContract {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../courses/software-hardware-security/course.toml"
        );
        AssignmentBuildContract::parse(&std::fs::read_to_string(path).unwrap()).unwrap()
    }

    #[test]
    fn repository_course_contract_keeps_published_assignments() {
        // Pins only what is already published. Adding an assignment to the
        // TOML must not need a change here.
        let contract = repository_course_contract();
        assert_eq!(
            contract.course_definition_key(),
            "software-hardware-security"
        );
        for key in [
            "shellcoding-lab3-task-1",
            "shellcoding-lab3-task-2",
            "shellcoding-lab3-task-3a",
            "shellcoding-lab3-task-3b",
        ] {
            let assignment = contract.assignment(key).unwrap();
            assert_eq!(assignment.backend(), AssignmentBackend::Instance);
            assert_eq!(assignment.version(), "1.0.1");
            assert_eq!(assignment.stages().len(), 1);
            assert_eq!(assignment.stages()[0].source(), AnswerSource::PureRandom);
        }
        let task1 = contract.assignment("week4-malware-task-1").unwrap();
        assert_eq!(task1.backend(), AssignmentBackend::Artifact);
        assert_eq!(task1.version(), "1.0.2");
        assert_eq!(task1.stages()[0].source(), AnswerSource::Builder);
        assert_eq!(task1.build().unwrap().outputs().len(), 3);
        let task2 = contract.assignment("week4-malware-task-2").unwrap();
        assert_eq!(task2.backend(), AssignmentBackend::Artifact);
        assert_eq!(task2.version(), "1.0.2");
        assert_eq!(task2.stages().len(), 12);
    }

    #[test]
    fn course_shape_accepts_artifact_instance_and_static() {
        let input = format!(
            "{VALID}\n[[categories.assignments]]\nid = \"instance-task\"\nname = \"Instance\"\nbackend = \"instance\"\n[categories.assignments.build]\ndirectory = \"assignments/instance\"\nbuilder = {{ shell = {{ entrypoint = \"setup.sh\" }} }}\n[[categories.assignments.build.output]]\nkind = {{ instance = \"image.txt\" }}\n[[categories.assignments]]\nid = \"static-task\"\nname = \"Static\"\nbackend = \"static\"\n"
        );
        let contract = AssignmentBuildContract::parse(&input).unwrap();
        assert_eq!(contract.course_definition_key(), "test-course");
        assert_eq!(contract.assignments().len(), 3);
        assert_eq!(
            contract.assignment("instance-task").unwrap().backend(),
            AssignmentBackend::Instance
        );
        assert!(
            contract
                .assignment("static-task")
                .unwrap()
                .build()
                .is_none()
        );
    }

    #[test]
    fn rejects_backend_and_output_mismatch() {
        assert!(
            AssignmentBuildContract::parse(
                &VALID.replace("backend = \"artifact\"", "backend = \"instance\"")
            )
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "kind = { resource = \"task.bin\" }",
                "kind = { instance = \"image.txt\" }"
            ))
            .is_err()
        );
    }

    #[test]
    fn rejects_unknown_fields_traversal_and_duplicate_keys() {
        assert!(
            AssignmentBuildContract::parse(
                &VALID.replace("name = \"Course\"", "name = \"Course\"\nunknown = true")
            )
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "directory = \"assignments/download\"",
                "directory = \"../download\""
            ))
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(
                &VALID.replace("key = \"binary\"", "key = \"../binary\"")
            )
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(
                &VALID.replace("kind = \"pure_random\"", "kind = \"unknown\"")
            )
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "kind = \"pure_random\"",
                "kind = \"pure_random\", length = 32"
            ))
            .is_err()
        );
        let duplicate = format!(
            "{VALID}\n[[categories.assignments.build.output]]\nkey = \"binary\"\nkind = {{ resource = \"other.bin\" }}\n"
        );
        assert!(AssignmentBuildContract::parse(&duplicate).is_err());
    }

    #[test]
    fn builder_answers_require_one_source_and_reuse_is_explicit() {
        let builder = VALID.replace(
            "flag = { kind = \"pure_random\" }",
            "answer = { kind = \"builder\" }, allow_generated_answer_reuse = true",
        );
        let parsed = AssignmentBuildContract::parse(&builder).unwrap();
        let stage = &parsed.assignment("download-task").unwrap().stages()[0];
        assert_eq!(stage.source(), AnswerSource::Builder);
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "flag = { kind = \"pure_random\" }, allow_generated_answer_reuse = true"
            ))
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "answer = { kind = \"builder\" }, flag = { kind = \"pure_random\" }"
            ))
            .is_err()
        );
        assert!(
            AssignmentBuildContract::parse(&VALID.replace(
                "flag = { kind = \"pure_random\" }",
                "answer = { kind = \"unknown\" }"
            ))
            .is_err()
        );
    }

    #[test]
    fn requires_database_shaped_course_definition_key() {
        assert!(
            AssignmentBuildContract::parse(
                &VALID.replace("course_definition_key = \"test-course\"\n", "")
            )
            .is_err()
        );
        for invalid_key in ["ab", "Test-course", "test_course", "test-course-é"] {
            assert!(
                AssignmentBuildContract::parse(&VALID.replace(
                    "course_definition_key = \"test-course\"",
                    &format!("course_definition_key = \"{invalid_key}\"")
                ))
                .is_err()
            );
        }
    }
}
