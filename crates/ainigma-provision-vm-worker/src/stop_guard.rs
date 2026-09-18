//! Stop guards (tombstones) for confirmed VM termination.
//!
//! After a `stop`/`destroy` is *confirmed* (process dead, loopback port
//! closed), the worker writes a per-`instance_id` guard file. While the guard
//! exists, `ProvisionedVm::start` for the same `instance_id` is blocked: a
//! delayed or duplicate start must not silently recreate a VM that was
//! intentionally stopped. The guard is removed only by an explicit `clear`
//! (e.g. a deliberate restart).
//!
//! Fail-closed everywhere: a guard file that exists but cannot be read or
//! parsed still blocks a start.

use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// Why a stop guard was written.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StopGuardReason {
    /// A confirmed `stop`: the VM is gone, its storage is intact.
    Stopped,
    /// A confirmed `destroy`: the VM is gone and its storage was wiped.
    Destroyed,
}

/// A tombstone recording that a named VM was confirmed stopped/destroyed.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StopGuard {
    pub instance_id: crate::config::InstanceId,
    #[serde(with = "system_time_epoch_seconds")]
    pub stopped_at: SystemTime,
    pub reason: StopGuardReason,
}

/// Per-`instance_id` stop guard files under a directory.
///
/// Guard files are JSON and written atomically (temp file + fsync + rename +
/// directory fsync), so a concurrent reader never observes a half-written
/// tombstone.
#[derive(Debug, Clone)]
pub struct StopGuardStore {
    dir: PathBuf,
}

impl Default for StopGuardStore {
    /// The default store: a worker-owned subdirectory beside SmolVM's VM data
    /// (`<smolvm cache>/ainigma-vm-worker/stop-guards`). Deliberately outside
    /// any VM's data directory, so a `destroy`'s storage wipe cannot remove
    /// the tombstone.
    fn default() -> Self {
        let dir = smolvm::agent::vm_cache_root()
            .parent()
            .map(|smolvm_root| smolvm_root.join("ainigma-vm-worker").join("stop-guards"))
            .unwrap_or_else(|| PathBuf::from("/tmp/ainigma-vm-worker/stop-guards"));
        Self { dir }
    }
}

impl StopGuardStore {
    /// A store rooted at an explicit directory (tests, custom deployments).
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Self { dir: dir.into() }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The guard file path for `instance_id`.
    pub fn path(&self, instance_id: &crate::config::InstanceId) -> Result<PathBuf, io::Error> {
        validate_guard_name(instance_id.as_str())?;
        Ok(self.dir.join(format!("{}.json", instance_id.as_str())))
    }

    /// Load the guard for `instance_id`.
    ///
    /// - `Ok(None)` — no guard file: a start is allowed.
    /// - `Ok(Some(guard))` — a valid guard: a start must be blocked.
    /// - `Err` — a guard file exists but could not be read or parsed. Callers
    ///   must treat this fail-closed: an unreadable tombstone still blocks.
    pub fn load(
        &self,
        instance_id: &crate::config::InstanceId,
    ) -> Result<Option<StopGuard>, io::Error> {
        let path = self.path(instance_id)?;
        match fs::read(&path) {
            Ok(bytes) => {
                let guard: StopGuard = serde_json::from_slice(&bytes)
                    .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
                Ok(Some(guard))
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// Atomically write a guard (temp file + fsync + rename + directory
    /// fsync). Overwrites any existing guard for the same `instance_id`.
    pub fn write(&self, guard: &StopGuard) -> Result<(), io::Error> {
        fs::create_dir_all(&self.dir)?;
        let path = self.path(&guard.instance_id)?;
        let tmp = self
            .dir
            .join(format!("{}.tmp-{}", guard.instance_id, std::process::id()));
        {
            let mut file = fs::File::create(&tmp)?;
            file.write_all(
                &serde_json::to_vec(guard)
                    .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?,
            )?;
            file.sync_all()?;
        }
        fs::rename(&tmp, &path)?;
        sync_dir(&self.dir)?;
        Ok(())
    }

    /// Remove the guard for `instance_id`. Idempotent: a missing guard is not
    /// an error.
    pub fn clear(&self, instance_id: &crate::config::InstanceId) -> Result<(), io::Error> {
        let path = self.path(instance_id)?;
        match fs::remove_file(path) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error),
        }
    }
}

/// Guard file names are derived from `instance_id`; reject anything that could
/// escape the guard directory. `VmSpec::validate` already restricts instance
/// ids to `[A-Za-z0-9-]`; this is defense in depth for direct store use.
fn validate_guard_name(instance_id: &str) -> Result<(), io::Error> {
    let valid = !instance_id.is_empty()
        && instance_id.len() <= 255
        && instance_id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-');
    if valid {
        Ok(())
    } else {
        Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("instance id {instance_id:?} is not safe as a guard file name"),
        ))
    }
}

/// Persist the directory entry created by the guard rename.
#[cfg(unix)]
fn sync_dir(dir: &Path) -> io::Result<()> {
    let fd = fs::File::open(dir)?;
    fd.sync_data()
}

#[cfg(not(unix))]
fn sync_dir(_dir: &Path) -> io::Result<()> {
    Ok(())
}

mod system_time_epoch_seconds {
    use serde::{Deserialize, Deserializer, Serializer};
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    pub fn serialize<S>(time: &SystemTime, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let secs = time
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        serializer.serialize_u64(secs)
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<SystemTime, D::Error>
    where
        D: Deserializer<'de>,
    {
        let secs = u64::deserialize(deserializer)?;
        Ok(UNIX_EPOCH + Duration::from_secs(secs))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::UNIX_EPOCH;

    static TEMP_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    fn temp_counter() -> u64 {
        TEMP_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    fn temp_store() -> (StopGuardStore, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "ainigma-guard-test-{}-{}",
            std::process::id(),
            temp_counter()
        ));
        let store = StopGuardStore::new(dir.clone());
        (store, dir)
    }

    fn guard(id: &str) -> StopGuard {
        StopGuard {
            instance_id: crate::config::InstanceId::from(id),
            stopped_at: SystemTime::now(),
            reason: StopGuardReason::Stopped,
        }
    }

    fn id(s: &str) -> crate::config::InstanceId {
        crate::config::InstanceId::from(s)
    }

    #[test]
    fn guard_write_then_load_roundtrip() {
        let (store, dir) = temp_store();
        let value = guard("vm-roundtrip");
        store.write(&value).expect("write should succeed");
        let loaded = store
            .load(&id("vm-roundtrip"))
            .expect("load should succeed")
            .expect("guard should be present");
        assert_eq!(loaded.instance_id, value.instance_id);
        assert_eq!(loaded.reason, value.reason);
        assert_eq!(
            loaded
                .stopped_at
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_secs(),
            value
                .stopped_at
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_secs(),
            "the timestamp survives the roundtrip (second precision)"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn guard_load_missing_returns_none() {
        let (store, dir) = temp_store();
        assert!(
            store
                .load(&id("vm-missing"))
                .expect("load should succeed")
                .is_none(),
            "a missing guard is None, not an error"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn guard_clear_removes_the_file() {
        let (store, dir) = temp_store();
        store.write(&guard("vm-clear")).expect("write");
        assert!(store.load(&id("vm-clear")).unwrap().is_some(), "written");
        store.clear(&id("vm-clear")).expect("clear");
        assert!(store.load(&id("vm-clear")).unwrap().is_none(), "cleared");
        // Clearing a missing guard is not an error.
        store.clear(&id("vm-clear")).expect("clear is idempotent");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn guard_write_leaves_no_temp_file_behind() {
        let (store, dir) = temp_store();
        store.write(&guard("vm-temp")).expect("write");
        let leftovers: Vec<String> = std::fs::read_dir(&dir)
            .expect("read dir")
            .filter_map(|entry| entry.ok())
            .filter(|entry| entry.file_name().to_string_lossy().contains(".tmp-"))
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(leftovers.is_empty(), "no temp files remain: {leftovers:?}");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn guard_corrupt_file_is_an_error_not_none() {
        let (store, dir) = temp_store();
        std::fs::create_dir_all(&dir).expect("create dir");
        std::fs::write(store.path(&id("vm-corrupt")).unwrap(), b"not json at all")
            .expect("write corrupt file");
        assert!(
            store.load(&id("vm-corrupt")).is_err(),
            "a corrupt tombstone is an error (fail-closed), never None"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn guard_rejects_path_traversal_instance_ids() {
        let (store, _dir) = temp_store();
        assert!(store.load(&id("a/b")).is_err(), "slash is rejected");
        assert!(store.load(&id("..")).is_err(), "dot-dot is rejected");
        assert!(store.load(&id("")).is_err(), "empty is rejected");
        assert!(store.path(&id("a/b")).is_err(), "path() rejects too");
    }

    #[test]
    fn guard_overwrite_replaces_the_previous_guard() {
        let (store, dir) = temp_store();
        let first = guard("vm-overwrite");
        store.write(&first).expect("first write");
        let second = StopGuard {
            reason: StopGuardReason::Destroyed,
            ..first.clone()
        };
        store.write(&second).expect("second write");
        let loaded = store.load(&id("vm-overwrite")).unwrap().unwrap();
        assert_eq!(loaded.reason, StopGuardReason::Destroyed, "overwritten");
        std::fs::remove_dir_all(&dir).ok();
    }
}
