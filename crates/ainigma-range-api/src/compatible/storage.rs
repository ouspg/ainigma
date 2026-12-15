//! Single-process ownership of one private directory. Only the derived model
//! IDs, selected profiles, bound addresses and display names are persisted.
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::OsStr,
    fs::File,
    io::{self, Read, Write},
    os::unix::fs::MetadataExt,
    path::Path,
};

use rustix::{
    fd::OwnedFd,
    fs::{AtFlags, FlockOperation, Mode, OFlags, flock, fstat, fsync, openat, renameat, unlinkat},
    process::geteuid,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::Profile;
use crate::{
    catalog::{token, valid_name},
    error::Error,
    files,
    model::JsonObject,
};

const STATE: &str = "endpoints.json";
const TEMP: &str = ".endpoints.json.tmp";
const MAX_STATE: u64 = 512 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Configuration {
    owner: Uuid,
    profiles: Vec<JsonObject<Definition>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    id: String,
    base_url: String,
    #[serde(default)]
    efforts: BTreeMap<String, Vec<String>>,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct State<T> {
    owner: Uuid,
    endpoints: T,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Entry {
    pub profile: String,
    pub base_url: String,
    pub name: String,
    pub models: Vec<String>,
}

pub(super) struct Storage(OwnedFd);

fn private_read(dir: &OwnedFd, name: &OsStr, limit: u64) -> io::Result<Vec<u8>> {
    let file = File::from(openat(
        dir,
        name,
        OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK,
        Mode::empty(),
    )?);
    let meta = file.metadata()?;
    if !meta.is_file()
        || meta.uid() != geteuid().as_raw()
        || meta.mode() & 0o077 != 0
        || meta.nlink() != 1
        || meta.len() > limit
    {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(bytes)
}

impl Storage {
    pub fn open(path: &Path, owner: Uuid) -> Result<(Self, BTreeMap<String, Profile>), Error> {
        Self::read_profiles(path, owner, true)
    }

    pub fn approved(path: &Path, owner: Uuid, profile: &str) -> Result<Profile, Error> {
        // Provisioning and rotation only read the administrator's configuration.
        let (_, mut profiles) = Self::read_profiles(path, owner, false)?;
        profiles.remove(profile).ok_or(Error::InvalidInput)
    }

    fn read_profiles(
        path: &Path,
        owner: Uuid,
        writer: bool,
    ) -> Result<(Self, BTreeMap<String, Profile>), Error> {
        let file = path.file_name().ok_or(Error::InvalidInput)?;
        if !path.is_absolute() || file == STATE || file == TEMP || owner.is_nil() {
            return Err(Error::InvalidInput);
        }
        let dir = files::directory(path.parent().ok_or(Error::InvalidInput)?)
            .map_err(|_| Error::Unavailable)?;
        let stat = fstat(&dir).map_err(|_| Error::Unavailable)?;
        if stat.st_uid != geteuid().as_raw() || stat.st_mode & 0o077 != 0 {
            return Err(Error::Forbidden);
        }
        // A second API must never overwrite this process's newer snapshot.
        if writer {
            flock(&dir, FlockOperation::NonBlockingLockExclusive).map_err(|_| Error::Conflict)?;
        }
        let bytes = private_read(&dir, file, 256 * 1024).map_err(|_| Error::Unavailable)?;
        let JsonObject(config): JsonObject<Configuration> =
            serde_json::from_slice(&bytes).map_err(|_| Error::InvalidInput)?;
        if config.owner != owner || config.profiles.len() > 8 {
            return Err(Error::InvalidInput);
        }
        let mut profiles = BTreeMap::new();
        for JsonObject(def) in config.profiles {
            if !token(&def.id, 32, b"._-") || profiles.contains_key(&def.id) {
                return Err(Error::InvalidInput);
            }
            profiles.insert(def.id, Profile::new(def.base_url, def.efforts)?);
        }
        Ok((Self(dir), profiles))
    }

    pub fn load(
        &self,
        owner: Uuid,
        profiles: &BTreeMap<String, Profile>,
    ) -> Result<Vec<Entry>, Error> {
        let bytes = match private_read(&self.0, STATE.as_ref(), MAX_STATE) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(_) => return Err(Error::Unavailable),
        };
        let JsonObject(state): JsonObject<State<Vec<JsonObject<Entry>>>> =
            serde_json::from_slice(&bytes).map_err(|_| Error::InvalidInput)?;
        if state.owner != owner {
            return Err(Error::Forbidden);
        }
        let mut entries = Vec::new();
        let mut ids = BTreeSet::new();
        for JsonObject(entry) in state.endpoints {
            let profile = profiles.get(&entry.profile).ok_or(Error::InvalidInput)?;
            if profile.base_url() != entry.base_url
                || !ids.insert(entry.profile.clone())
                || !valid_name(&entry.name)
                || !Profile::valid_models(&entry.models)
            {
                return Err(Error::InvalidInput);
            }
            entries.push(entry);
        }
        Ok(entries)
    }

    pub fn replace(&self, owner: Uuid, endpoints: &[Entry]) -> Result<(), Error> {
        let bytes = serde_json::to_vec(&State { owner, endpoints }).map_err(|_| Error::Internal)?;
        if bytes.len() as u64 > MAX_STATE {
            return Err(Error::TooLarge);
        }
        let dir = &self.0;
        // An interrupted write can only leave the reserved staging name.
        match unlinkat(dir, TEMP, AtFlags::empty()) {
            Ok(()) | Err(rustix::io::Errno::NOENT) => (),
            Err(_) => return Err(Error::Unavailable),
        }
        let mut file = File::from(
            openat(
                dir,
                TEMP,
                OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::CLOEXEC | OFlags::NOFOLLOW,
                Mode::RUSR | Mode::WUSR,
            )
            .map_err(|_| Error::Unavailable)?,
        );
        file.write_all(&bytes)
            .and_then(|_| file.sync_all())
            .map_err(|_| Error::Unavailable)?;
        renameat(dir, TEMP, dir, STATE).map_err(|_| Error::Unavailable)
    }

    pub fn sync(&self) -> Result<(), Error> {
        fsync(&self.0).map_err(|_| Error::Unavailable)
    }
}
