//! Read local operator files through directory descriptors, without following
//! symlinks or trusting a file size across a concurrent replacement.
use std::{
    ffi::OsStr,
    fs::File,
    io::{self, Read},
    path::{Component, Path},
};

use axum::body::Bytes;
use rustix::{
    fd::OwnedFd,
    fs::{CWD, Mode, OFlags, openat},
};

fn invalid() -> io::Error {
    io::Error::other("invalid local file")
}

pub fn directory(path: &Path) -> io::Result<OwnedFd> {
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW;
    let mut fd = openat(CWD, ".", flags, Mode::empty())?;
    for part in path.components() {
        match part {
            Component::RootDir | Component::Normal(_) => {
                fd = openat(&fd, part.as_os_str(), flags, Mode::empty())?;
            }
            Component::CurDir => (),
            _ => return Err(invalid()),
        }
    }
    Ok(fd)
}

pub fn read(
    directory: &OwnedFd,
    name: impl AsRef<OsStr>,
    remaining: &mut u64,
) -> io::Result<Bytes> {
    let file = File::from(openat(
        directory,
        name.as_ref(),
        OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK,
        Mode::empty(),
    )?);
    let metadata = file.metadata()?;
    if !metadata.is_file() || metadata.len() > *remaining {
        return Err(invalid());
    }
    let mut bytes = Vec::new();
    file.take(*remaining + 1).read_to_end(&mut bytes)?;
    *remaining = remaining
        .checked_sub(bytes.len() as u64)
        .ok_or_else(invalid)?;
    Ok(bytes.into())
}
