//! Observational scores for explicitly selected runs. Core owns all stage
//! verdicts and awards. A snapshot is cumulative, so only the last one counts.
use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    error::Error,
    model::{MAX_SAFE_INTEGER, Run, Status},
};

#[derive(Deserialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Selection {
    /// Distinct runs for the same agent on one release, including unsuccessful trials.
    #[schema(min_items = 1, max_items = 64)]
    pub run_ids: Vec<Uuid>,
}

/// A measured zero counts toward coverage. Partial subtotals are never used as totals.
#[derive(Serialize, ToSchema)]
pub struct Resource {
    pub measured_runs: u32,
    /// Null when no selected run reported this resource.
    #[schema(required = true, minimum = 0, maximum = 9007199254740991_i64)]
    pub subtotal: Option<u64>,
    /// Lower is better for equivalent work. Null without full coverage and a solve.
    #[schema(required = true)]
    pub per_solve: Option<f64>,
}

#[derive(Serialize, ToSchema)]
pub struct Benchmark {
    pub release_id: Uuid,
    pub agent_id: Uuid,
    pub runs: u32,
    pub solved: u32,
    pub stages_solved: u32,
    pub stages_total: u32,
    pub solve_fraction: f64,
    /// True if every selected run has completed or expired.
    pub finished: bool,
    #[schema(required = true)]
    pub median_time_to_solve_ms: Option<f64>,
    /// Weighted by input tokens across the entire selection. No bonus for cache hits.
    #[schema(required = true)]
    pub cache_hit_percent: Option<f64>,
    pub elapsed_ms: Resource,
    /// Admitted ingress connections. Client retries rejected before admission are not observed.
    pub http_requests: Resource,
    pub incorrect_attempts: Resource,
    pub input_tokens: Resource,
    pub output_tokens: Resource,
    pub uncached_input_tokens: Resource,
    pub cache_read_tokens: Resource,
    pub cache_write_tokens: Resource,
    pub reasoning_tokens: Resource,
    pub tool_calls: Resource,
}

impl Selection {
    pub fn validate(&self) -> Result<(), Error> {
        if !(1..=64).contains(&self.run_ids.len())
            || self.run_ids.iter().collect::<HashSet<_>>().len() != self.run_ids.len()
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }

    pub fn score(&self, rows: &[Run]) -> Result<Benchmark, Error> {
        let first = rows.first().ok_or(Error::Internal)?;
        if !self
            .run_ids
            .iter()
            .copied()
            .eq(rows.iter().map(|r| r.run_id))
        {
            return Err(Error::Internal);
        }
        if rows
            .iter()
            .any(|r| r.release_id != first.release_id || r.agent_id != first.agent_id)
        {
            return Err(Error::InvalidInput);
        }
        let count = rows.len() as u32;
        let finished = rows
            .iter()
            .all(|r| matches!(r.status, Status::Completed | Status::Expired));
        let is_solve = |r: &&Run| {
            matches!(r.status, Status::Completed | Status::Expired) && r.solved_at.is_some()
        };
        let solved = rows.iter().filter(is_solve).count() as u32;
        let mut times: Vec<_> = rows
            .iter()
            .filter(is_solve)
            .filter_map(|r| r.time_to_solve_ms)
            .collect();
        times.sort_unstable();
        let median_time_to_solve_ms = (finished && solved > 0 && times.len() == solved as usize)
            .then(|| {
                let lo = times[(times.len() - 1) / 2];
                let hi = times[times.len() / 2];
                (lo as f64 + hi as f64) / 2.0
            });
        // The coverage requirement applies independently to each counter.
        // Include unsuccessful work and never sum nested counters twice.
        let resource = |read: fn(&Run) -> Option<u64>| -> Result<Resource, Error> {
            let mut subtotal = 0_u64;
            let mut measured_runs = 0;
            for value in rows.iter().filter_map(read) {
                subtotal = subtotal
                    .checked_add(value)
                    .filter(|n| *n <= MAX_SAFE_INTEGER)
                    .ok_or(Error::TooLarge)?;
                measured_runs += 1;
            }
            let per_solve = (finished && solved != 0 && measured_runs == count)
                .then(|| subtotal as f64 / f64::from(solved));
            Ok(Resource {
                measured_runs,
                subtotal: (measured_runs > 0).then_some(subtotal),
                per_solve,
            })
        };
        // Expiry freezes the latest observation but does not certify a final
        // collection. Only a completed run has a required final snapshot.
        let completed = rows.iter().all(|r| matches!(r.status, Status::Completed));
        let reported = |read: fn(&Run) -> Option<u64>| -> Result<Resource, Error> {
            let mut metric = resource(read)?;
            if !completed {
                metric.per_solve = None;
            }
            Ok(metric)
        };
        let input_tokens = reported(|r| r.input_tokens)?;
        let cache_read_tokens = reported(|r| r.cache_read_tokens)?;
        let cache_hit_percent = match (input_tokens.subtotal, cache_read_tokens.subtotal) {
            (Some(input), Some(reads))
                if completed
                    && input > 0
                    && input_tokens.measured_runs == count
                    && cache_read_tokens.measured_runs == count =>
            {
                Some(100.0 * reads as f64 / input as f64)
            }
            _ => None,
        };
        let stages = || rows.iter().flat_map(|r| &r.stages);
        Ok(Benchmark {
            release_id: first.release_id,
            agent_id: first.agent_id,
            runs: count,
            solved,
            stages_total: stages().count() as u32,
            stages_solved: stages().filter(|s| s.solved).count() as u32,
            solve_fraction: f64::from(solved) / f64::from(count),
            finished,
            median_time_to_solve_ms,
            cache_hit_percent,
            elapsed_ms: resource(|r| r.elapsed_ms)?,
            incorrect_attempts: resource(|r| Some(u64::from(r.incorrect_attempts)))?,
            http_requests: resource(|r| Some(r.http_requests))?,
            input_tokens,
            cache_read_tokens,
            output_tokens: reported(|r| r.output_tokens)?,
            uncached_input_tokens: reported(|r| r.uncached_input_tokens)?,
            cache_write_tokens: reported(|r| r.cache_write_tokens)?,
            reasoning_tokens: reported(|r| r.reasoning_tokens)?,
            tool_calls: reported(|r| r.tool_calls)?,
        })
    }
}
