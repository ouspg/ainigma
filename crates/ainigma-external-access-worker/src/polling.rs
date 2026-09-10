//! Poll scheduling and local recovery. The queue receipt controls each retry
//! of work that can have an external effect.

use crate::{
    database::{DatabaseErrorKind, DatabaseRecovery},
    invitations,
    platform::ExternalPlatform,
    reconciliation, repositories,
};
use sqlx::PgPool;
use std::{collections::HashMap, error::Error, time::Duration};
use tokio::time::Instant;
use uuid::Uuid;

/// The maximum time between progress logs in watch mode.
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(300);

/// The outcome counts of one polling pass. A pass covers all configured
/// providers. The counts select the log level for the pass.
#[derive(Debug, Default)]
pub(crate) struct PassSummary {
    invitations_started: usize,
    invitations_failed: usize,
    repositories_ready: usize,
    repositories_failed: usize,
    reconciled: usize,
    webhooks_acknowledged: usize,
    webhooks_leased: usize,
    full_sweeps: usize,
    incomplete_providers: usize,
}

impl PassSummary {
    /// Return true when the pass changed work or found an incomplete provider.
    /// An idle pass uses the `debug` level in watch mode.
    fn has_activity(&self) -> bool {
        self.invitations_started
            + self.invitations_failed
            + self.repositories_ready
            + self.repositories_failed
            + self.reconciled
            + self.webhooks_acknowledged
            + self.webhooks_leased
            + self.incomplete_providers
            > 0
    }
}

/// The delay before a retry after a database failure. The delay grows from
/// five seconds to a maximum of 60 seconds. It includes jitter, so two workers
/// do not retry at the same moment.
#[derive(Default)]
struct Backoff {
    failures: u32,
}

impl Backoff {
    /// Return the delay before the next retry and count the failure. The delay
    /// doubles from five seconds to a maximum of 60 seconds. Each call adds
    /// jitter, so two workers do not retry at the same moment.
    fn next_delay(&mut self) -> Duration {
        let ceiling_ms = (5_000_u64 << self.failures.min(4)).min(60_000);
        self.failures = self.failures.saturating_add(1);
        let jitter = (Uuid::new_v4().as_u128() as u64) % (ceiling_ms / 5 + 1);
        Duration::from_millis(ceiling_ms - jitter)
    }

    /// Clear the failure count after a successful pass.
    fn reset(&mut self) {
        self.failures = 0;
    }
}

/// The next complete reconciliation sweep for one provider. An authoritative
/// sweep waits for the normal interval. An incomplete sweep uses the backoff
/// delay. Thus a failed snapshot cannot delay recovery for five minutes.
#[derive(Default)]
pub(crate) struct SweepSchedule {
    next_due: Option<Instant>,
    backoff: Backoff,
}

impl SweepSchedule {
    /// Return true when a complete sweep can start now.
    fn is_due(&self, now: Instant) -> bool {
        self.next_due.is_none_or(|deadline| deadline <= now)
    }

    /// Record a finished sweep. An authoritative sweep waits for the
    /// configured full-sweep interval. An incomplete sweep uses the backoff
    /// delay.
    fn completed(&mut self, now: Instant, authoritative: bool, full_sweep_interval: Duration) {
        let delay = if authoritative {
            self.backoff.reset();
            full_sweep_interval
        } else {
            self.backoff.next_delay()
        };
        self.next_due = Some(now + delay);
    }
}

/// Process all configured providers in one pass. The pass uses the same route
/// in watch mode and in one-shot mode. A complete sweep starts at the
/// configured full-sweep interval. A provider failure becomes a recorded job
/// outcome. A database error stops the pass and goes to the outer loop for
/// classification.
pub(crate) async fn poll_pass<'a, P: ExternalPlatform + 'a>(
    database: &PgPool,
    platforms: impl Iterator<Item = &'a P>,
    schedules: &mut HashMap<&'static str, SweepSchedule>,
    full_sweep_interval: Duration,
) -> Result<PassSummary, Box<dyn Error>> {
    let mut summary = PassSummary::default();
    for platform in platforms {
        if platform.is_rate_limited() {
            summary.incomplete_providers += 1;
            continue;
        }
        let schedule = schedules.entry(platform.kind()).or_default();
        let full_sweep = schedule.is_due(Instant::now());
        let outcome =
            reconciliation::poll_with_webhooks(database, platform, None, None, full_sweep).await?;
        if full_sweep {
            schedule.completed(Instant::now(), outcome.authoritative, full_sweep_interval);
            summary.full_sweeps += 1;
        }
        summary.reconciled += outcome.reconciled;
        summary.webhooks_acknowledged += outcome.webhooks_acknowledged;
        summary.webhooks_leased += outcome.webhooks_leased;
        summary.incomplete_providers += usize::from(!outcome.authoritative);

        let invitations = invitations::invite_pending(database, platform, None, None).await?;
        summary.invitations_started += invitations.started;
        summary.invitations_failed += invitations.failed;
        let repositories =
            repositories::provision_repositories(database, platform, None, None).await?;
        summary.repositories_ready += repositories.ready;
        summary.repositories_failed += repositories.failed;
    }
    Ok(summary)
}

/// Run the polling loop. A retry repeats a complete pass, not one HTTP
/// operation. A database error can occur after a provider effect or a commit.
/// The retry must claim the durable queue delivery again and adopt an existing
/// provider resource.
pub(crate) async fn run(
    watch: bool,
    interval: Duration,
    mut pass: impl AsyncFnMut() -> Result<PassSummary, Box<dyn Error>>,
) -> Result<(), Box<dyn Error>> {
    let mut backoff = Backoff::default();
    let mut last_heartbeat = None::<Instant>;
    loop {
        let started = Instant::now();
        let delay = match pass().await {
            Ok(summary) => {
                let recovered = backoff.failures > 0;
                backoff.reset();
                let heartbeat =
                    last_heartbeat.is_none_or(|last| last.elapsed() >= HEARTBEAT_INTERVAL);
                let span = tracing::info_span!(
                    "poll_pass",
                    duration_ms = started.elapsed().as_millis() as u64,
                    invitations_started = summary.invitations_started,
                    invitations_failed = summary.invitations_failed,
                    repositories_ready = summary.repositories_ready,
                    repositories_failed = summary.repositories_failed,
                    reconciled = summary.reconciled,
                    webhooks_acknowledged = summary.webhooks_acknowledged,
                    webhooks_leased = summary.webhooks_leased,
                    full_sweeps = summary.full_sweeps,
                    authoritative = summary.incomplete_providers == 0,
                    incomplete_providers = summary.incomplete_providers,
                    recovered,
                    heartbeat,
                );
                let _entered = span.enter();
                if !watch || recovered || heartbeat || summary.has_activity() {
                    tracing::info!("polling pass completed");
                    last_heartbeat = Some(Instant::now());
                } else {
                    tracing::debug!("idle polling pass completed");
                }
                if !watch {
                    return Ok(());
                }
                interval
            }
            Err(error) => {
                let database_error = DatabaseErrorKind::classify(error.as_ref());
                let retryable = database_error
                    .is_some_and(|kind| kind.recovery() == DatabaseRecovery::RetryPass);
                if !watch || !retryable {
                    tracing::error!(%error, ?database_error, retryable, "polling stopped");
                    return Err(error);
                }
                let delay = backoff.next_delay();
                tracing::warn!(
                    %error, ?database_error, failures = backoff.failures,
                    retry_in_ms = delay.as_millis() as u64,
                    duration_ms = started.elapsed().as_millis() as u64,
                    "database unavailable; queued work will recover on a later pass"
                );
                delay
            }
        };
        tokio::time::sleep(delay).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A long outage increases the delay to a maximum of one minute. A
    /// successful pass resets the delay. The test checks the limits and does
    /// not wait.
    #[test]
    fn backoff_grows_caps_and_resets() {
        let mut backoff = Backoff::default();
        for ceiling in [5, 10, 20, 40, 60, 60, 60] {
            let delay = backoff.next_delay();
            assert!(delay >= Duration::from_millis(ceiling * 800));
            assert!(delay <= Duration::from_secs(ceiling));
        }
        backoff.reset();
        assert!(backoff.next_delay() <= Duration::from_secs(5));
    }

    /// A failed snapshot retries after the backoff delay, not after the
    /// configured full-sweep interval. Only an authoritative sweep restores
    /// the configured interval.
    #[test]
    fn failed_sweeps_do_not_advance_the_success_interval() {
        let now = Instant::now();
        let full_sweep_interval = Duration::from_secs(300);
        let mut schedule = SweepSchedule::default();
        assert!(schedule.is_due(now));
        schedule.completed(now, false, full_sweep_interval);
        assert!(!schedule.is_due(now));
        assert!(schedule.is_due(now + Duration::from_secs(5)));
        schedule.completed(now, true, full_sweep_interval);
        assert!(!schedule.is_due(now + Duration::from_secs(299)));
        assert!(schedule.is_due(now + full_sweep_interval));
        schedule.completed(now + full_sweep_interval, false, full_sweep_interval);
        assert!(schedule.is_due(now + full_sweep_interval + Duration::from_secs(5)));
    }

    /// The watch loop continues through a temporary outage and starts the work
    /// again. A later outage uses the initial backoff. A permanent error stops
    /// the loop. Tokio moves virtual time forward, so the test does not wait.
    #[tokio::test(start_paused = true)]
    async fn watch_recovers_and_resets_backoff_but_stops_on_permanent_errors() {
        let mut calls = Vec::new();
        let result = run(true, Duration::from_secs(30), async || {
            calls.push(Instant::now());
            match calls.len() {
                1 | 2 | 4 => Err(sqlx::Error::PoolTimedOut.into()),
                3 => Ok(PassSummary::default()),
                _ => Err(sqlx::Error::Configuration("bad configuration".into()).into()),
            }
        })
        .await;
        assert!(result.is_err());
        assert_eq!(calls.len(), 5);
        for (index, lower, upper) in [(0, 4, 5), (1, 8, 10), (2, 30, 30), (3, 4, 5)] {
            let elapsed = calls[index + 1] - calls[index];
            assert!(elapsed >= Duration::from_secs(lower));
            assert!(elapsed <= Duration::from_secs(upper));
        }
    }

    /// One-shot polling does not retry an error, not even a temporary outage.
    #[tokio::test(start_paused = true)]
    async fn one_shot_returns_the_first_error() {
        let mut attempts = 0;
        assert!(
            run(false, Duration::from_secs(30), async || {
                attempts += 1;
                Err(sqlx::Error::PoolTimedOut.into())
            })
            .await
            .is_err()
        );
        assert_eq!(attempts, 1);
    }
}
