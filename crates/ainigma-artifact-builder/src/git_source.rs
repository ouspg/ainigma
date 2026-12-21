//! Read a single local commit without checking out files, applying filters,
//! consulting a parent repository, or following replacement objects.

use super::{Catalog, CatalogSnapshot, MAX_ROOT_ENTRIES, SourceFile, open_beneath};
use crate::contract::MAX_RANGE_BYTES;
use std::fs::File;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{ChildStdin, ChildStdout, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};
use tokio_util::sync::CancellationToken;

const TIMEOUT: Duration = Duration::from_secs(60);
// mode, space, filename, NUL, binary SHA-256 object ID.
const MAX_TREE_BYTES: u64 = (MAX_ROOT_ENTRIES * (6 + 1 + 255 + 1 + 32)) as u64;

fn valid_id(id: &str) -> bool {
    matches!(id.len(), 40 | 64)
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

pub(super) fn discover(
    root: &File,
    revision: Option<&str>,
    stop: &CancellationToken,
) -> Result<Option<Catalog>, String> {
    if revision.is_some_and(|id| !valid_id(id)) {
        return Err("challenge revision must be a full lowercase Git commit ID".into());
    }
    let repo = match open_beneath(root, Path::new(".git"), true) {
        Ok(repo) => repo,
        Err(error) if error.kind() == io::ErrorKind::NotFound && revision.is_none() => {
            return Ok(None);
        }
        Err(error) => {
            return Err(format!(
                "cannot open challenge root's .git directory: {error}"
            ));
        }
    };
    for name in ["commondir", "objects/info/alternates"] {
        if !missing(&repo, Path::new(name))? {
            return Err(format!(
                "challenge repository must be self-contained (found .git/{name})"
            ));
        }
    }

    // The pinned directory is opened component by component with O_NOFOLLOW.
    // Git only sees its own repository and no credentials from the worker.
    let mut command = Command::new("git");
    let directory = repo.as_raw_fd();
    // SAFETY: repo stays open through spawn. Only the child changes directory,
    // using async-signal-safe fchdir without resolving the path a second time.
    unsafe {
        command.pre_exec(move || {
            if libc::fchdir(directory) == -1 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = command
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap_or_default())
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("GIT_ALLOW_PROTOCOL", "")
        .args([
            "--git-dir=.",
            "--work-tree=.",
            "--no-replace-objects",
            "--no-lazy-fetch",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "cat-file",
            "-Z",
            "--batch-command=%(objectname) %(objecttype) %(objectsize) %(objectmode)",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|error| format!("cannot start Git for challenge catalog: {error}"))?;
    let mut git = Batch {
        input: child.stdin.take().unwrap(),
        output: BufReader::new(child.stdout.take().unwrap()),
    };
    // Only the reader can block on pipes. On any failure, dropping both ends
    // terminates the batch, and the supervisor always reaps the child.
    thread::scope(|scope| {
        let reader = scope.spawn(move || git.catalog(&repo, revision));
        let deadline = Instant::now() + TIMEOUT;
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if !stop.is_cancelled() && Instant::now() < deadline => {
                    thread::sleep(Duration::from_millis(10))
                }
                other => {
                    let _ = child.kill();
                    child
                        .wait()
                        .map_err(|error| format!("cannot reap Git: {error}"))?;
                    return Err(match other {
                        Err(error) => format!("cannot wait for Git: {error}"),
                        _ if stop.is_cancelled() => "cancelled challenge Git read".into(),
                        _ => "timed out reading challenge Git repository".into(),
                    });
                }
            }
        };
        let tracks = reader.join().map_err(|_| "Git reader panicked")??;
        if !status.success() {
            return Err(format!("cannot read challenge Git repository: {status}"));
        }
        Ok(tracks)
    })
}

struct Batch {
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

struct Header {
    id: String,
    kind: String,
    mode: String,
    size: u64,
}

impl Batch {
    fn catalog(&mut self, repo: &File, revision: Option<&str>) -> Result<Option<Catalog>, String> {
        let requested = revision.unwrap_or("HEAD");
        let commit = self.header("info", requested).map_err(|e| e.to_string())?;
        let Some(commit) = commit else {
            if revision.is_none() && unborn(repo)? {
                return Ok(None);
            }
            return Err(format!("challenge Git commit '{requested}' is unavailable"));
        };
        if commit.kind != "commit" || revision.is_some_and(|id| id != commit.id) {
            return Err(format!(
                "challenge revision '{requested}' is not an exact commit"
            ));
        }
        // Resolve HEAD just once. Every subsequent lookup starts at this ID.
        let id = commit.id;
        let directories = self.directories(&id).map_err(|e| e.to_string())?;
        let mut snapshot = CatalogSnapshot::default();
        for name in directories {
            let path = format!("{name}/challenge.toml");
            let Some((bytes, _)) = self
                .blob(&id, &path, MAX_RANGE_BYTES as u64)
                .map_err(|error| format!("{path}: {error}"))?
            else {
                // A missing blob and an absent path have the same batch
                // response. A damaged repository must not drop a track.
                let tree = self
                    .tree(&id, &name)
                    .map_err(|error| format!("{name}: {error}"))?;
                let entries = tree_entries(&tree, id.len() / 2)
                    .map_err(|error| format!("{name}: {error}"))?;
                if entries.iter().any(|entry| entry.name == b"challenge.toml") {
                    return Err(format!("{path}: missing Git object"));
                }
                continue;
            };
            snapshot
                .add(
                    Path::new(&name),
                    bytes.as_slice(),
                    Some(&id),
                    |relative, limit| {
                        let file = format!("{name}/{}", relative.display());
                        let (contents, executable) = self
                            .blob(&id, &file, limit)?
                            .ok_or_else(|| io::Error::other("missing committed input"))?;
                        Ok(SourceFile::new(contents, executable))
                    },
                )
                .map_err(|error| format!("{path}: {error}"))?;
        }
        Ok(Some(snapshot.tracks))
    }

    fn header(&mut self, command: &str, object: &str) -> io::Result<Option<Header>> {
        write!(self.input, "{command} {object}\0")?;
        let mut bytes = Vec::new();
        // Missing object responses echo the requested path. Validated range
        // directory and input paths are each at most 1024 bytes.
        self.output.by_ref().take(4096).read_until(0, &mut bytes)?;
        if bytes.pop() != Some(0) {
            return Err(io::Error::other("missing or oversized Git response"));
        }
        let line = std::str::from_utf8(&bytes).map_err(io::Error::other)?;
        if line.strip_suffix(" missing") == Some(object) {
            return Ok(None);
        }
        let fields: Vec<_> = line.split(' ').collect();
        let [id, kind, size, mode] = fields.as_slice() else {
            return Err(io::Error::other("malformed Git object header"));
        };
        if !valid_id(id) {
            return Err(io::Error::other("invalid Git object ID"));
        }
        Ok(Some(Header {
            id: (*id).into(),
            kind: (*kind).into(),
            mode: (*mode).into(),
            size: size.parse().map_err(io::Error::other)?,
        }))
    }

    fn contents(&mut self, header: &Header, limit: u64) -> io::Result<Vec<u8>> {
        if header.size > limit {
            return Err(io::Error::other(format!(
                "Git object exceeds {limit} bytes"
            )));
        }
        // Check the path's type, mode and size before asking Git for its bytes.
        // Reading the resolved object ID also keeps the body tied to the lookup.
        let actual = self
            .header("contents", &header.id)?
            .ok_or_else(|| io::Error::other("Git object disappeared while reading"))?;
        if actual.id != header.id || actual.kind != header.kind || actual.size != header.size {
            return Err(io::Error::other("Git object changed while reading"));
        }
        let mut bytes = vec![0; header.size as usize + 1];
        self.output.read_exact(&mut bytes)?;
        if bytes.pop() != Some(0) {
            return Err(io::Error::other("malformed Git object body"));
        }
        Ok(bytes)
    }

    fn blob(&mut self, id: &str, path: &str, limit: u64) -> io::Result<Option<(Vec<u8>, bool)>> {
        let Some(header) = self.header("info", &format!("{id}:{path}"))? else {
            return Ok(None);
        };
        if header.kind != "blob" || !matches!(header.mode.as_str(), "100644" | "100755") {
            return Err(io::Error::other("expected a regular committed file"));
        }
        Ok(Some((
            self.contents(&header, limit)?,
            header.mode == "100755",
        )))
    }

    fn tree(&mut self, id: &str, path: &str) -> io::Result<Vec<u8>> {
        let header = self
            .header("info", &format!("{id}:{path}"))?
            .filter(|header| header.kind == "tree")
            .ok_or_else(|| io::Error::other("missing Git tree"))?;
        self.contents(&header, MAX_TREE_BYTES)
    }

    fn directories(&mut self, id: &str) -> io::Result<Vec<String>> {
        let bytes = self.tree(id, "")?;
        let mut directories = Vec::new();
        for (index, entry) in tree_entries(&bytes, id.len() / 2)?.iter().enumerate() {
            if index >= MAX_ROOT_ENTRIES {
                return Err(io::Error::other(format!(
                    "more than {MAX_ROOT_ENTRIES} entries"
                )));
            }
            let name = std::str::from_utf8(entry.name).map_err(io::Error::other)?;
            if matches!(name, "" | "." | ".." | ".git")
                || name.len() > 255
                || name.contains('/')
                || name.chars().any(char::is_control)
            {
                return Err(io::Error::other("invalid Git root tree entry"));
            }
            match entry.mode {
                b"40000" => directories.push(name.to_owned()),
                b"100644" | b"100755" => {}
                _ => {
                    return Err(io::Error::other(format!(
                        "unsupported Git mode for '{name}'"
                    )));
                }
            }
        }
        Ok(directories)
    }
}

struct TreeEntry<'a> {
    mode: &'a [u8],
    name: &'a [u8],
}

// Git encodes a raw tree as repeated "<mode> <name>\0" plus a binary object ID.
// The entire tree has already been bounded by MAX_TREE_BYTES.
fn tree_entries(mut bytes: &[u8], id_bytes: usize) -> io::Result<Vec<TreeEntry<'_>>> {
    let invalid = || io::Error::other("invalid Git tree entry");
    let mut entries = Vec::new();
    while !bytes.is_empty() {
        let end = bytes
            .iter()
            .position(|byte| *byte == 0)
            .ok_or_else(invalid)?;
        let space = bytes[..end]
            .iter()
            .position(|byte| *byte == b' ')
            .ok_or_else(invalid)?;
        entries.push(TreeEntry {
            mode: &bytes[..space],
            name: &bytes[space + 1..end],
        });
        bytes = bytes.get(end + 1 + id_bytes..).ok_or_else(invalid)?;
    }
    Ok(entries)
}

fn missing(repo: &File, path: &Path) -> Result<bool, String> {
    match open_beneath(repo, path, false) {
        Ok(_) => Ok(false),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(true),
        Err(error) => Err(format!("cannot inspect .git/{}: {error}", path.display())),
    }
}

// A missing object for an existing branch signals a broken repository. Only
// a symbolic HEAD whose loose branch has not been created may use the working
// tree. For other ref storage we cannot prove absence and fail closed.
fn unborn(repo: &File) -> Result<bool, String> {
    let mut head = String::new();
    open_beneath(repo, Path::new("HEAD"), false)
        .and_then(|file| file.take(1025).read_to_string(&mut head))
        .map_err(|e| format!("cannot read Git HEAD: {e}"))?;
    let Some(reference) = head.trim_end().strip_prefix("ref: ") else {
        return Ok(false);
    };
    Ok(head.len() <= 1024
        && reference.starts_with("refs/heads/")
        && missing(repo, Path::new(reference))?
        && missing(repo, Path::new("packed-refs"))?
        && missing(repo, Path::new("reftable"))?)
}
