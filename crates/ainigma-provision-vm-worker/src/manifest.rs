//! The durable manifest: a local durable store of the registry (records).
//!
//! The manifest is **bookkeeping, not existence**: the host is the source of
//! truth for what is running, and `recover()` reconciles. Its jobs:
//! - a worker restart re-adopts running VMs *with full fidelity* (spec,
//!   incarnation, deadlines, last_activity, port) instead of quarantining
//!   everything;
//! - `recover()` resolves in-flight ops (`Starting`/`Stopping`) that their
//!   threads died with the previous process.
//!
//! Failure posture: an absent manifest is a first boot (empty); a corrupt or
//! unreadable manifest is **fail-open** — the supervisor starts with an empty
//! registry and `recover()` quarantines what it finds (the manifest must never
//! brick the worker). Writes are atomic (temp file + fsync + rename +
//! directory fsync), so a crash never leaves a torn file: it is always the
//! old or the new version.
//!
//! The store is a narrow trait so a later SQLite (`rusqlite`) implementation
//! is a drop-in swap: the supervisor is fully synchronous and is the single
//! writer (all record mutations flow through `poll_completions`/`tick` on the
//! caller thread).

use crate::error::{Result, WorkerError};
use crate::fleet::VmRecord;
use std::path::{Path, PathBuf};

/// A durable store of the registry records.
pub trait ManifestStore: Send {
    /// Load all records. An absent store is a first boot: `Ok(vec![])`.
    /// A corrupt or unreadable store is `Err` (the caller falls back to an
    /// empty registry + `recover()` quarantine — never refuses to start).
    fn load(&self) -> Result<Vec<VmRecord>>;
    /// Persist all records atomically.
    fn save(&self, records: &[VmRecord]) -> Result<()>;
}

/// The JSON-file manifest (the Phase 4 implementation). One JSON array of
/// records; human-readable and auditable, consistent with the stop guards.
#[derive(Debug, Clone)]
pub struct JsonFileManifestStore {
    path: PathBuf,
}

impl JsonFileManifestStore {
    pub fn new(path: impl Into<PathBuf>) -> Self {
        Self { path: path.into() }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// The default location: beside the stop guards
    /// (`<smolvm cache>/ainigma-vm-worker/manifest.json`).
    pub fn default_path() -> PathBuf {
        smolvm::agent::vm_cache_root()
            .parent()
            .map(|smolvm_root| smolvm_root.join("ainigma-vm-worker").join("manifest.json"))
            .unwrap_or_else(|| PathBuf::from("/tmp/ainigma-vm-worker/manifest.json"))
    }
}

impl ManifestStore for JsonFileManifestStore {
    fn load(&self) -> Result<Vec<VmRecord>> {
        let content = match std::fs::read_to_string(&self.path) {
            Ok(content) => content,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => {
                return Err(WorkerError::Manifest {
                    path: self.path.display().to_string(),
                    detail: error.to_string(),
                });
            }
        };
        serde_json::from_str(&content).map_err(|error| WorkerError::Manifest {
            path: self.path.display().to_string(),
            detail: error.to_string(),
        })
    }

    fn save(&self, records: &[VmRecord]) -> Result<()> {
        let parent = self.path.parent();
        if let Some(parent) = parent {
            std::fs::create_dir_all(parent)?;
        }
        let json =
            serde_json::to_string_pretty(records).map_err(|error| WorkerError::Manifest {
                path: self.path.display().to_string(),
                detail: format!("serialize: {error}"),
            })?;
        // Atomic: write a temp file in the same directory, fsync, rename
        // over the manifest, then fsync the directory (the rename itself is
        // durable only once the directory entry is on disk).
        let tmp = self.path.with_extension("json.tmp");
        {
            let mut file = std::fs::File::create(&tmp)?;
            use std::io::Write;
            file.write_all(json.as_bytes())?;
            file.sync_all()?;
        }
        std::fs::rename(&tmp, &self.path)?;
        fsync_dir(parent);
        Ok(())
    }
}

/// Best-effort directory fsync (the rename's durability).
fn fsync_dir(dir: Option<&Path>) {
    let Some(dir) = dir else {
        return;
    };
    if let Ok(handle) = std::fs::File::open(dir) {
        let _ = handle.sync_all();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{ImageRef, ResourceSpec, VmSpec};
    use std::time::Duration;

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    fn spec(id: &str) -> VmSpec {
        VmSpec {
            instance_id: crate::config::InstanceId::from(id),
            assignment_id: crate::config::AssignmentId::from("assign-a"),
            image: ImageRef::RootfsDir(PathBuf::from("/tmp/rootfs")),
            resources: ResourceSpec::default(),
            service: None,
            lifetime: Duration::from_secs(60),
            warn_ahead: Duration::from_secs(300),
        }
    }

    fn store() -> (JsonFileManifestStore, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-manifest-test-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let path = dir.join("manifest.json");
        (JsonFileManifestStore::new(path.clone()), dir)
    }

    #[test]
    fn load_of_an_absent_store_is_an_empty_first_boot() {
        let (store, dir) = store();
        let records = store.load().expect("absent store loads empty");
        assert!(records.is_empty());
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn save_then_load_roundtrips_the_records() {
        let (store, dir) = store();
        let mut records = vec![
            VmRecord::new_running(spec("vm-m1"), 1),
            VmRecord::new_running(spec("vm-m2"), 3),
        ];
        records[0].incarnation = 7;
        store.save(&records).expect("save");
        let back = store.load().expect("load");
        assert_eq!(back.len(), 2);
        assert_eq!(back[0].instance_id().as_str(), "vm-m1");
        assert_eq!(back[0].incarnation, 7);
        assert_eq!(back[1].instance_id().as_str(), "vm-m2");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_corrupt_manifest_is_an_error_not_a_panic() {
        let (store, dir) = store();
        std::fs::create_dir_all(&dir).expect("dir");
        std::fs::write(store.path(), "{ not json").expect("write");
        let error = store.load().expect_err("corrupt manifest is an error");
        assert!(matches!(error, WorkerError::Manifest { .. }), "{error}");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn a_save_is_atomic_a_crash_leaves_the_old_or_new_version() {
        // A rename is atomic: after a successful save the file is the new
        // version; a failed save (e.g. a full disk) leaves the old version
        // intact. Here: save twice, the second wins, no temp file remains.
        let (store, dir) = store();
        let first = vec![VmRecord::new_running(spec("vm-first"), 1)];
        store.save(&first).expect("first save");
        let second = vec![VmRecord::new_running(spec("vm-second"), 1)];
        store.save(&second).expect("second save");
        let back = store.load().expect("load");
        assert_eq!(back[0].instance_id().as_str(), "vm-second");
        assert!(
            !store.path().with_extension("json.tmp").exists(),
            "no temp file left"
        );
        std::fs::remove_dir_all(&dir).ok();
    }
}
