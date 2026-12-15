//! A range worker registers and builds from the same immutable input bytes.

use crate::configured::{hash_field, hex};
use crate::contract::{Builder, TaskBuildContract};
use rustix::fs::{AtFlags, Dir, FileType, Mode, OFlags, openat, statat};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{DirBuilder, File};
use std::io::{self, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf, absolute};
use std::sync::Arc;

const MAX_SOURCE_BYTES: u64 = 64 * 1024 * 1024;
const MAX_SOURCE_FILES: usize = 4096;
const MAX_ROOT_ENTRIES: usize = 4096;

// Bound the whole in-memory catalog as well as each individual track.
#[derive(Default)]
struct SnapshotBudget {
    bytes: u64,
    files: usize,
}

const MAX_CATALOG_BYTES: u64 = 512 * 1024 * 1024;
const MAX_CATALOG_FILES: usize = 32_768;

struct SourceFile {
    contents: Vec<u8>,
    executable: bool,
    digest: [u8; 32],
}

pub struct RangeSource {
    inventory: Value,
    tasks: BTreeMap<String, BTreeMap<String, Arc<SourceFile>>>,
}

impl RangeSource {
    pub fn discover(root: &Path) -> Result<BTreeMap<String, (TaskBuildContract, Self)>, String> {
        let directory = open_directory(root)
            .map_err(|error| format!("cannot open challenge root '{}': {error}", root.display()))?;
        let names = child_directories(&directory)
            .map_err(|error| format!("cannot scan challenge root '{}': {error}", root.display()))?;
        let mut tracks = BTreeMap::new();
        let mut budget = SnapshotBudget::default();
        for name in names {
            let child = open_beneath(&directory, &name, true)
                .map_err(|error| format!("cannot open '{}': {error}", name.display()))?;
            let path = name.join("challenge.toml");
            let file = match open_beneath(&child, Path::new("challenge.toml"), false) {
                Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
                result => {
                    result.map_err(|error| format!("cannot open '{}': {error}", path.display()))?
                }
            };
            if file.metadata().map_err(|error| error.to_string())?.nlink() != 1 {
                return Err(format!("'{}' must not be hard linked", path.display()));
            }
            let contract = TaskBuildContract::read_range(file)
                .map_err(|error| format!("{}: {error}", path.display()))?;
            let key = contract.track_key().to_owned();
            if tracks.contains_key(&key) {
                return Err(format!("{}: duplicate track_key '{key}'", path.display()));
            }
            // Build paths are root-relative, but only the opened child may
            // supply this track's inputs.
            let source = Self::snapshot(&contract, &child, &name, Path::new(""), &mut budget)
                .map_err(|error| format!("{}: {error}", path.display()))?;
            tracks.insert(key, (contract, source));
        }
        Ok(tracks)
    }

    /// Only read files named by this contract, inside the directory containing it.
    /// Shared inputs are opened and hashed once, even across build directories.
    pub fn load(
        contract: &TaskBuildContract,
        contract_path: &Path,
        project_root: &Path,
    ) -> Result<Self, String> {
        let project_root = absolute(project_root).map_err(|error| error.to_string())?;
        let contract_path = absolute(contract_path).map_err(|error| error.to_string())?;
        let (base, directory) = contract_directory(&contract_path)
            .map_err(|error| format!("cannot open range contract: {error}"))?;
        Self::snapshot(
            contract,
            &directory,
            base,
            &project_root,
            &mut SnapshotBudget::default(),
        )
    }

    fn snapshot(
        contract: &TaskBuildContract,
        directory: &File,
        base: &Path,
        project_root: &Path,
        budget: &mut SnapshotBudget,
    ) -> Result<Self, String> {
        let mut inventory = contract.inventory().map_err(|error| error.to_string())?;
        let mut remaining = MAX_SOURCE_BYTES;
        let mut shared = BTreeMap::new();
        let mut tasks = BTreeMap::new();
        for (index, task) in contract.tasks().iter().enumerate() {
            let build = task.build().ok_or("missing range build")?;
            let Builder::Shell(shell) = build.builder();
            let build_dir = project_root.join(build.directory());
            let relative = build_dir.strip_prefix(base).map_err(|_| {
                format!(
                    "build directory for '{}' must be inside the contract directory",
                    task.key()
                )
            })?;
            let entry = &mut inventory["tasks"][index];
            // Version the encoding and frame every variable length field. The
            // normalized public task excludes selectors and track-wide policy.
            entry.sort_all_objects();
            let definition = serde_json::to_vec(&(
                contract.track_key(),
                &*entry,
                build.directory(),
                shell.entrypoint(),
                build.parameters(),
                build.outputs()[0].path(),
            ))
            .map_err(|error| error.to_string())?;
            let mut hasher = Sha256::new();
            hasher.update(b"ainigma-range-task-source-v1\0");
            hash_field(&mut hasher, &definition);
            let mut files = BTreeMap::new();
            for name in task.range_inputs().ok_or("missing range inputs")? {
                let path = relative.join(name);
                let file = if let Some(file) = shared.get(&path) {
                    Arc::clone(file)
                } else {
                    if shared.len() >= MAX_SOURCE_FILES {
                        return Err(format!("range source exceeds {MAX_SOURCE_FILES} files"));
                    }
                    if budget.files >= MAX_CATALOG_FILES {
                        return Err(format!("range catalog exceeds {MAX_CATALOG_FILES} files"));
                    }
                    let limit = remaining.min(MAX_CATALOG_BYTES - budget.bytes);
                    let file =
                        Arc::new(SourceFile::read(directory, &path, limit).map_err(|error| {
                            format!("cannot snapshot '{}': {error}", path.display())
                        })?);
                    budget.files += 1;
                    budget.bytes += file.contents.len() as u64;
                    remaining -= file.contents.len() as u64;
                    shared.insert(path, Arc::clone(&file));
                    file
                };
                hash_field(&mut hasher, name.as_bytes());
                hasher.update([u8::from(file.executable)]);
                hasher.update(file.digest);
                files.insert(name.clone(), file);
            }
            tasks.insert(task.key().to_owned(), files);
            entry["digest"] = hex(&hasher.finalize()).into();
            if let Some(alias) = task.range_alias() {
                entry["alias"] = alias.into();
            }
        }
        Ok(Self { inventory, tasks })
    }

    pub fn inventory(&self) -> &Value {
        &self.inventory
    }

    /// The caller owns a fresh, private scratch directory containing `dest`.
    pub fn materialize(&self, task_key: &str, dest: &Path) -> Result<(), String> {
        let files = self.tasks.get(task_key).ok_or("unknown range task")?;
        DirBuilder::new()
            .mode(0o700)
            .create(dest)
            .map_err(|error| format!("cannot create task source directory: {error}"))?;
        for (name, file) in files {
            file.write(&dest.join(name))
                .map_err(|error| format!("cannot materialize '{name}': {error}"))?;
        }
        Ok(())
    }
}

impl SourceFile {
    fn read(directory: &File, path: &Path, remaining: u64) -> io::Result<Self> {
        let file = open_beneath(directory, path, false)?;
        let metadata = file.metadata()?;
        if !metadata.is_file() || metadata.nlink() != 1 {
            return Err(io::Error::other(
                "expected a regular file without hard links",
            ));
        }
        let length = metadata.len();
        if length > remaining {
            return Err(io::Error::other(
                "range inputs exceed 64 MiB per track or 512 MiB in total",
            ));
        }
        let mut contents = Vec::with_capacity(length as usize + 1);
        file.take(length + 1).read_to_end(&mut contents)?;
        if contents.len() as u64 != length {
            return Err(io::Error::other("input changed while reading"));
        }
        Ok(Self {
            digest: Sha256::digest(&contents).into(),
            contents,
            executable: metadata.mode() & 0o111 != 0,
        })
    }

    fn write(&self, path: &Path) -> io::Result<()> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(path.parent().expect("validated relative input"))?;
        File::options()
            .write(true)
            .create_new(true)
            .mode(if self.executable { 0o700 } else { 0o600 })
            .open(path)?
            .write_all(&self.contents)
    }
}

fn child_directories(root: &File) -> io::Result<Vec<PathBuf>> {
    let mut names = Vec::new();
    for entry in Dir::read_from(root)? {
        let entry = entry?;
        let name = OsStr::from_bytes(entry.file_name().to_bytes());
        if name == "." || name == ".." {
            continue;
        }
        if names.len() >= MAX_ROOT_ENTRIES {
            return Err(io::Error::other(format!(
                "more than {MAX_ROOT_ENTRIES} entries"
            )));
        }
        names.push(PathBuf::from(name));
    }
    names.sort_unstable();
    let mut directories = Vec::new();
    for name in names {
        let entry = statat(root, &name, AtFlags::SYMLINK_NOFOLLOW)?;
        match FileType::from_raw_mode(entry.st_mode) {
            FileType::Directory => directories.push(name),
            FileType::Symlink => {
                return Err(io::Error::other(format!(
                    "symlink '{}' in challenge root",
                    name.display()
                )));
            }
            _ => {}
        }
    }
    Ok(directories)
}

fn open_directory(path: &Path) -> io::Result<File> {
    let path = absolute(path)?;
    let relative = path.strip_prefix("/").map_err(io::Error::other)?;
    open_beneath(&File::open("/")?, relative, true)
}

fn contract_directory(path: &Path) -> io::Result<(&Path, File)> {
    let base = path
        .parent()
        .ok_or_else(|| io::Error::other("missing directory"))?;
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::other("missing filename"))?;
    let directory = open_directory(base)?;
    let contract = open_beneath(&directory, Path::new(name), false)?;
    if !contract.metadata()?.is_file() {
        return Err(io::Error::other("expected a regular file"));
    }
    Ok((base, directory))
}

// Open one component at a time relative to the already-open parent. Checking
// symlink_metadata or canonicalizing before opening would leave a race.
fn open_beneath(root: &File, path: &Path, directory: bool) -> io::Result<File> {
    let mut parent = root.try_clone()?;
    let mut components = path.components().peekable();
    while let Some(part) = components.next() {
        let Component::Normal(name) = part else {
            return Err(io::Error::other("expected a path beneath the source root"));
        };
        let mut flags =
            OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY;
        if directory || components.peek().is_some() {
            flags |= OFlags::DIRECTORY;
        }
        parent = openat(&parent, name, flags, Mode::empty())?.into();
    }
    Ok(parent)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::contract::tests::{INSTANCE, RANGE};
    use std::fs;
    use std::os::unix::fs::{PermissionsExt, symlink};
    use tempfile::{TempDir, tempdir};

    fn repository() -> TempDir {
        let project = tempdir().unwrap();
        let build = project.path().join("private/tasks");
        fs::create_dir_all(build.join("src")).unwrap();
        fs::write(build.join("entrypoint.sh"), "exit 1\n").unwrap();
        fs::write(build.join("src/app"), b"original").unwrap();
        fs::write(build.join("other"), b"unrelated").unwrap();
        project
    }

    fn load(root: &Path, toml: &str) -> Result<RangeSource, String> {
        let path = root.join("private/tasks.toml");
        fs::write(&path, toml).unwrap();
        let contract = TaskBuildContract::parse(toml).unwrap();
        RangeSource::load(&contract, &path, root)
    }

    fn task(inputs: &[&str]) -> String {
        INSTANCE.replace("builder =", &format!("inputs = {inputs:?}\nbuilder ="))
    }

    fn two_tasks() -> String {
        let first = task(&["src/app"]);
        let other = task(&["other"])
            .replace("task-one", "task-two")
            .replace("alias = \"first\"", "");
        format!("duration_seconds = 40\n{RANGE}{first}{other}")
    }

    #[test]
    fn each_lease_receives_only_its_registered_bytes_and_safe_modes() {
        let project = repository();
        let root = project.path();
        let build = root.join("private/tasks");
        fs::set_permissions(build.join("src/app"), fs::Permissions::from_mode(0o777)).unwrap();
        fs::set_permissions(
            build.join("entrypoint.sh"),
            fs::Permissions::from_mode(0o644),
        )
        .unwrap();
        symlink("missing", build.join("ignored")).unwrap();
        let snapshot = load(root, &two_tasks()).unwrap();
        let inventory = snapshot.inventory();
        assert_eq!(inventory["track_key"], "test-range");
        assert_eq!(inventory["duration_seconds"], 40);
        assert_eq!(inventory["tasks"][0]["alias"], "first");
        assert!(inventory["tasks"][1].get("alias").is_none());
        for secret in ["private", "src/app", "original", "entrypoint.sh", "INPUT"] {
            assert!(!inventory.to_string().contains(secret));
        }
        fs::remove_dir_all(build).unwrap();
        let dest = root.join("first");
        assert!(snapshot.materialize("missing", &dest).is_err());
        snapshot.materialize("task-one", &dest).unwrap();
        assert!(snapshot.materialize("task-one", &dest).is_err());
        assert_eq!(fs::read(dest.join("src/app")).unwrap(), b"original");
        assert_eq!(fs::read(dest.join("entrypoint.sh")).unwrap(), b"exit 1\n");
        assert_eq!(fs::read_dir(&dest).unwrap().count(), 2);
        for (name, mode) in [
            ("", 0o700),
            ("src", 0o700),
            ("src/app", 0o700),
            ("entrypoint.sh", 0o600),
        ] {
            assert_eq!(fs::metadata(dest.join(name)).unwrap().mode() & 0o7777, mode);
        }
        fs::write(dest.join("entrypoint.sh"), "modified").unwrap();
        let next = root.join("second");
        snapshot.materialize("task-two", &next).unwrap();
        assert_eq!(fs::read(next.join("entrypoint.sh")).unwrap(), b"exit 1\n");
        assert_eq!(fs::read(next.join("other")).unwrap(), b"unrelated");
        assert!(!next.join("src").exists());
    }

    #[test]
    fn digest_tracks_each_tasks_effective_inputs() {
        let project = repository();
        let root = project.path();
        let build = root.join("private/tasks");
        let source = two_tasks();
        let before = load(root, &source).unwrap();
        let tasks = &before.inventory()["tasks"];
        let first = tasks[0]["digest"].as_str().unwrap();
        assert_eq!(first.len(), 64);
        assert!(
            first
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        );
        for (from, to) in [
            ("private/file", "private/changed"),
            ("points = 37", "points = 40"),
            ("image-id.txt", "instance.txt"),
            ("1.2.3", "1.2.4"),
            ("weight = 2", "weight = 3"),
        ] {
            let changed = load(root, &source.replace(from, to)).unwrap();
            assert_ne!(changed.inventory()["tasks"][0]["digest"], first, "{from}");
        }
        fs::copy(build.join("src/app"), build.join("renamed")).unwrap();
        let renamed = load(root, &source.replace("src/app", "renamed")).unwrap();
        assert_ne!(renamed.inventory()["tasks"][0]["digest"], first);
        fs::write(build.join("other"), "changed").unwrap();
        let updated = load(root, &source).unwrap();
        assert_eq!(updated.inventory()["tasks"][0]["digest"], first);
        assert_ne!(
            updated.inventory()["tasks"][1]["digest"],
            tasks[1]["digest"]
        );
        fs::set_permissions(build.join("src/app"), fs::Permissions::from_mode(0o700)).unwrap();
        let executable = load(root, &source).unwrap();
        assert_ne!(executable.inventory()["tasks"][0]["digest"], first);
        fs::write(build.join("entrypoint.sh"), "exit 2\n").unwrap();
        let changed = load(root, &source).unwrap();
        for index in 0..2 {
            assert_ne!(
                changed.inventory()["tasks"][index]["digest"],
                executable.inventory()["tasks"][index]["digest"]
            );
        }
    }

    #[test]
    fn digest_ignores_input_order_selectors_formatting_and_track_policy() {
        let one = repository();
        let two = repository();
        let left = format!("{RANGE}{}", task(&["other", "src/app"]));
        let right = format!("# note\n{RANGE}{}", task(&["src/app", "other"]))
            .replace("first", "alias")
            .replace("bucket_capacity = 20", "bucket_capacity = 21");
        let first = load(one.path(), &left).unwrap();
        let second = load(two.path(), &right).unwrap();
        assert_eq!(first.inventory()["duration_seconds"], 120);
        assert_eq!(
            first.inventory()["tasks"][0]["digest"],
            second.inventory()["tasks"][0]["digest"]
        );
    }

    #[test]
    fn rejects_missing_nonregular_linked_and_out_of_scope_inputs() {
        let project = repository();
        let root = project.path();
        let build = root.join("private/tasks");
        fs::write(root.join("outside"), "private").unwrap();
        symlink("src/app", build.join("linked")).unwrap();
        symlink("src", build.join("linked-dir")).unwrap();
        fs::hard_link(root.join("outside"), build.join("hard-linked")).unwrap();
        for path in ["missing", "src", "linked", "linked-dir/app", "hard-linked"] {
            assert!(
                load(root, &format!("{RANGE}{}", task(&[path]))).is_err(),
                "{path}"
            );
        }
        let outside = root.join("private-other");
        fs::create_dir(&outside).unwrap();
        fs::write(outside.join("entrypoint.sh"), "exit 0").unwrap();
        let source = format!("{RANGE}{INSTANCE}");
        let contract = TaskBuildContract::parse(&source).unwrap();
        let linked_contract = root.join("private/linked.toml");
        symlink("tasks.toml", &linked_contract).unwrap();
        assert!(RangeSource::load(&contract, &linked_contract, root).is_err());
        assert!(load(root, &source.replace("private/tasks", "private-other")).is_err());
        symlink("tasks", root.join("private/alias")).unwrap();
        assert!(load(root, &source.replace("private/tasks", "private/alias")).is_err());
        fs::remove_file(build.join("entrypoint.sh")).unwrap();
        symlink("src/app", build.join("entrypoint.sh")).unwrap();
        assert!(load(root, &source).is_err());
    }

    #[test]
    fn bounds_the_sum_of_inputs_before_allocating_file_contents() {
        let project = repository();
        let root = project.path();
        File::create(root.join("private/tasks/large"))
            .unwrap()
            .set_len(MAX_SOURCE_BYTES)
            .unwrap();
        let error = load(root, &format!("{RANGE}{}", task(&["large"])))
            .err()
            .unwrap();
        assert!(error.contains("64 MiB"));
    }
}
