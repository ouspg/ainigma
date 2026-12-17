//! Published selections are additional claim routes, never current inventories.
//! Keep only their pins. Read at most one scan snapshot and one leased snapshot
//! at a time, independently of the number of registered releases.

use crate::{BuildableVersion, POLL_SECONDS, STARTUP_TIMEOUT, TaskBuild};
use sqlx::{PgPool, Row, types::Json};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use tokio::sync::watch;
use tokio::time::{Duration, sleep, timeout};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

pub(super) type Loader<B> =
    Arc<dyn Fn(&str, &str, &CancellationToken) -> Result<B, String> + Send + Sync>;

pub(super) struct Release {
    pub track_key: String,
    pub source_revision: String,
    pub manifest_digest: String,
    pub task_digests: BTreeMap<String, String>,
}

impl Release {
    /// Recheck the selected inputs on every reload, including under the lease.
    pub async fn load<B: TaskBuild + 'static>(
        self: &Arc<Self>,
        loader: &Loader<B>,
    ) -> Result<B, String> {
        let loader = Arc::clone(loader);
        let release = Arc::clone(self);
        let stop = CancellationToken::new();
        let _cancel_on_drop = stop.clone().drop_guard();
        tokio::task::spawn_blocking(move || {
            let build = loader(&release.track_key, &release.source_revision, &stop)?;
            let inventory = build.range_inventory().ok_or("missing range inventory")?;
            if build.track_key() != release.track_key
                || inventory["source_revision"] != release.source_revision
                || release.task_digests.is_empty()
            {
                return Err("loaded source differs from the published release".into());
            }
            let tasks = inventory["tasks"]
                .as_array()
                .ok_or("missing source tasks")?;
            for (key, digest) in &release.task_digests {
                if !tasks
                    .iter()
                    .any(|task| task["key"] == *key && task["digest"] == *digest)
                {
                    return Err(format!("published input digest mismatch for '{key}'"));
                }
            }
            Ok(build)
        })
        .await
        .map_err(|error| error.to_string())?
    }

    pub fn selected_versions(
        &self,
        build: &impl TaskBuild,
    ) -> Result<Vec<BuildableVersion>, String> {
        let mut versions = build.buildable();
        versions.retain(|version| self.task_digests.contains_key(&version.task_key));
        if versions.len() != self.task_digests.len() {
            return Err("published selection contains an unbuildable task".into());
        }
        Ok(versions)
    }
}

/// Claim batches are append-only, so a refresh cannot reset the polling cursor.
#[derive(Default)]
pub(super) struct Availability {
    pub versions: Arc<Vec<BuildableVersion>>,
    pub releases: BTreeMap<String, Arc<Release>>,
    known: BTreeSet<BuildableVersion>,
}

impl Availability {
    pub fn new(versions: Vec<BuildableVersion>) -> Self {
        Self {
            known: versions.iter().cloned().collect(),
            versions: Arc::new(versions),
            ..Self::default()
        }
    }

    pub fn add(&mut self, release: Arc<Release>, versions: Vec<BuildableVersion>) {
        self.releases
            .insert(release.manifest_digest.clone(), release);
        for version in versions {
            if self.known.insert(version.clone()) {
                Arc::make_mut(&mut self.versions).push(version);
            }
        }
    }
}

async fn register(
    pool: &PgPool,
    process: Uuid,
    release_id: Uuid,
    release: Arc<Release>,
    versions: Vec<BuildableVersion>,
    available: &watch::Sender<Availability>,
) -> Result<(), Box<dyn std::error::Error>> {
    // All Git work finished before acquiring locks. Install routing before the
    // commit becomes visible, even if the acknowledgement is lost. A rollback
    // cannot authorize claims, and the next scan can retry the same selection.
    let mut tx = pool.begin().await?;
    let digest: String =
        sqlx::query_scalar("select private.register_range_historical_release($1, $2, $3, $4)")
            .bind(process)
            .bind(release_id)
            .bind(&release.source_revision)
            .bind(Json(&release.task_digests))
            .fetch_one(&mut *tx)
            .await?;
    if digest != release.manifest_digest {
        return Err("database returned a different historical manifest".into());
    }
    available.send_modify(|state| state.add(release, versions));
    tx.commit().await?;
    tracing::info!(%process, %release_id, manifest = %digest, "historical range release registered");
    Ok(())
}

pub(super) async fn scan<B: TaskBuild + 'static>(
    pool: &PgPool,
    process: Uuid,
    loader: &Loader<B>,
    available: &watch::Sender<Availability>,
) -> Result<(), Box<dyn std::error::Error>> {
    let mut after = None::<Uuid>;
    loop {
        let rows = timeout(
            STARTUP_TIMEOUT,
            sqlx::query(
                "select release_id, track_key, source_revision, manifest_digest, task_digests
             from private.range_builder_history($1, $2) order by release_id",
            )
            .bind(process)
            .bind(after)
            .fetch_all(pool),
        )
        .await??;
        if rows.is_empty() {
            return Ok(());
        }
        for row in rows {
            let release_id: Uuid = row.try_get("release_id")?;
            if after.is_some_and(|id| id >= release_id) {
                return Err("historical release cursor did not advance".into());
            }
            after = Some(release_id);
            let release = Arc::new(Release {
                track_key: row.try_get("track_key")?,
                source_revision: row.try_get("source_revision")?,
                manifest_digest: row.try_get("manifest_digest")?,
                task_digests: row.try_get::<Json<_>, _>("task_digests")?.0,
            });
            let versions = match release
                .load(loader)
                .await
                .and_then(|build| release.selected_versions(&build))
            {
                Ok(versions) => versions,
                Err(error) => {
                    tracing::warn!(%release_id, %error, "historical release unavailable; retrying next scan");
                    continue;
                }
            };
            match timeout(
                STARTUP_TIMEOUT,
                register(pool, process, release_id, release, versions, available),
            )
            .await
            {
                Ok(Ok(())) => {}
                Ok(Err(error)) => {
                    tracing::warn!(%release_id, %error, "historical registration failed; retrying next scan")
                }
                Err(_) => {
                    tracing::warn!(%release_id, "historical registration timed out; retrying next scan")
                }
            }
        }
    }
}

pub(super) async fn refresh<B: TaskBuild + 'static>(
    pool: &PgPool,
    process: Uuid,
    loader: &Loader<B>,
    available: &watch::Sender<Availability>,
) -> ! {
    loop {
        if let Err(error) = scan(pool, process, loader, available).await {
            tracing::warn!(%error, "historical release scan failed; retrying");
        }
        sleep(Duration::from_secs(POLL_SECONDS)).await;
    }
}
