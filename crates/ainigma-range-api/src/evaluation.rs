//! A plan is immutable. Trial clocks and scores belong to the existing range runs.
use std::collections::{BTreeMap, HashSet};

use serde::{Deserialize, Serialize};
use time::OffsetDateTime;
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    catalog::{token, valid_model_id},
    error::Error,
};

#[derive(Deserialize, Serialize, ToSchema, Eq, PartialEq, Hash)]
#[serde(deny_unknown_fields)]
pub struct EvaluationConfiguration {
    pub provider: String,
    pub model: String,
    pub harness: String,
    #[serde(
        default,
        deserialize_with = "crate::model::present",
        skip_serializing_if = "Option::is_none"
    )]
    #[schema(nullable = false)]
    pub effort: Option<String>,
    #[schema(minimum = 1, maximum = 20)]
    repetitions: u8,
    #[schema(minimum = 1)]
    timeout_seconds: u32,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationRequest {
    request_id: Uuid,
    release_id: Uuid,
    agent_id: Uuid,
    #[schema(min_items = 1, max_items = 64)]
    task_ids: Vec<Uuid>,
    #[serde(deserialize_with = "crate::model::objects")]
    #[schema(min_items = 1, max_items = 8)]
    pub configurations: Vec<EvaluationConfiguration>,
}

impl EvaluationRequest {
    pub fn validate(&self) -> Result<(), Error> {
        if !(1..=64).contains(&self.task_ids.len())
            || self.task_ids.iter().collect::<HashSet<_>>().len() != self.task_ids.len()
            || !(1..=8).contains(&self.configurations.len())
            || self.configurations.iter().collect::<HashSet<_>>().len() != self.configurations.len()
            || self.configurations.iter().any(|c| {
                !token(&c.provider, 64, b"._-")
                    || !token(&c.harness, 64, b"._-")
                    || !valid_model_id(&c.model)
                    || c.effort
                        .as_ref()
                        .is_some_and(|level| !token(level, 32, b"_-"))
                    || !(1..=20).contains(&c.repetitions)
                    || c.timeout_seconds == 0
            })
            || self.task_ids.len()
                * self
                    .configurations
                    .iter()
                    .map(|c| usize::from(c.repetitions))
                    .sum::<usize>()
                > 100
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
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
    evaluation_id: Uuid,
    agent_id: Uuid,
    release_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    created_at: OffsetDateTime,
    status: EvaluationStatus,
    trial_count: u32,
    finished_count: u32,
}

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EvaluationList {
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

#[derive(Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationTrial {
    configuration_index: u8,
    repetition: u8,
    task_id: Uuid,
    task_key: String,
    #[schema(required = true)]
    run_id: Option<Uuid>,
    status: TrialStatus,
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
    evaluation_id: Uuid,
    agent_id: Uuid,
    release_id: Uuid,
    #[serde(with = "time::serde::rfc3339")]
    created_at: OffsetDateTime,
    status: EvaluationStatus,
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
    #[schema(min_length = 1, max_length = 15000)]
    pub prompt: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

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
            "status":"running","configurations":[config,second],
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
}
