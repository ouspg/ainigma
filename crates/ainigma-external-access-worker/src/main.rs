mod database;
mod github;
mod http;
mod invitations;
mod platform;
mod polling;
mod providers;
mod reconciliation;
mod repositories;
#[cfg(test)]
mod tests;

use clap::{Parser, Subcommand};
use providers::PlatformRegistry;
use sqlx::postgres::PgPoolOptions;
use std::{env, error::Error, time::Duration};

/// All work and invitation targets come from the database queues.
#[derive(Debug, Parser)]
#[command(
    name = "ainigma-external-access-worker",
    about = "Process queued external course access and repository work"
)]
struct Arguments {
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Process the queued work one time, or watch continuously.
    Poll {
        /// Keep polling after the first pass.
        #[arg(long)]
        watch: bool,
        /// The number of seconds between passes in watch mode. The minimum
        /// value is one second.
        #[arg(long, default_value_t = 30)]
        interval_seconds: u64,
        /// The number of seconds between complete reconciliation sweeps. The
        /// minimum value is one second.
        #[arg(long, default_value_t = 300)]
        full_sweep_seconds: u64,
    },
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()),
        )
        .init();
    let Arguments {
        command:
            Command::Poll {
                watch,
                interval_seconds,
                full_sweep_seconds,
            },
    } = Arguments::parse();
    // Parse configuration immediately, but let the polling loop handle an
    // unavailable database on the first pass just like a later outage.
    let database = PgPoolOptions::new()
        .max_connections(5)
        .connect_lazy(&required_env("DATABASE_URL")?)?;
    let platforms = PlatformRegistry::from_env().await?;
    let mut schedules = Default::default();
    let full_sweep_interval = Duration::from_secs(full_sweep_seconds.max(1));
    polling::run(
        watch,
        Duration::from_secs(interval_seconds.max(1)),
        async || {
            polling::poll_pass(
                &database,
                platforms.iter(),
                &mut schedules,
                full_sweep_interval,
            )
            .await
        },
    )
    .await
}

/// Read a required environment variable. Return an error when the variable is
/// absent.
fn required_env(name: &str) -> Result<String, Box<dyn Error>> {
    env::var(name).map_err(|_| format!("{name} must be set").into())
}

#[cfg(test)]
mod cli_tests {
    use super::*;

    /// The CLI can only poll the queues. An operator command cannot set an
    /// identity or a delivery method.
    #[test]
    fn accepts_polling_and_rejects_manual_dispatch_and_filters() {
        assert!(Arguments::try_parse_from(["worker", "poll"]).is_ok());
        assert!(
            Arguments::try_parse_from(["worker", "poll", "--watch", "--interval-seconds", "5"])
                .is_ok()
        );
        assert!(
            Arguments::try_parse_from(["worker", "poll", "--full-sweep-seconds", "60"]).is_ok()
        );
        for command in ["invite", "mark-invited"] {
            assert!(Arguments::try_parse_from(["worker", command]).is_err());
        }
        for option in ["--course-id", "--profile-id", "--email", "--by"] {
            assert!(Arguments::try_parse_from(["worker", "poll", option, "value"]).is_err());
        }
    }
}
