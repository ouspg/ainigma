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
use tokio_util::sync::CancellationToken;

#[path = "git_source.rs"]
mod git;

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

pub(crate) type Catalog = BTreeMap<String, (TaskBuildContract, RangeSource)>;

#[derive(Default)]
struct CatalogSnapshot {
    tracks: Catalog,
    budget: SnapshotBudget,
}

impl CatalogSnapshot {
    fn add(
        &mut self,
        base: &Path,
        file: impl Read,
        revision: Option<&str>,
        read: impl FnMut(&Path, u64) -> io::Result<SourceFile>,
    ) -> Result<(), String> {
        let contract = TaskBuildContract::read_range(file)?;
        let key = contract.track_key().to_owned();
        if self.tracks.contains_key(&key) {
            return Err(format!("duplicate track_key '{key}'"));
        }
        // Build paths are root-relative, but only the directory containing
        // the contract may supply this track's inputs.
        let mut source =
            RangeSource::snapshot(&contract, base, Path::new(""), &mut self.budget, read)?;
        if let Some(id) = revision {
            source.inventory["source_revision"] = id.into();
        }
        self.tracks.insert(key, (contract, source));
        Ok(())
    }
}

/// Retain the configured directory, including when HEAD no longer has any tracks.
pub(crate) struct GitRepository(File);

impl GitRepository {
    pub fn at_revision(&self, revision: &str, stop: &CancellationToken) -> Result<Catalog, String> {
        git::discover(&self.0, Some(revision), stop)?.ok_or_else(|| "missing Git repository".into())
    }
}

impl RangeSource {
    /// Committed catalogs always use Git objects. A plain directory or an
    /// unborn repository uses a filesystem snapshot without a Git revision.
    pub fn discover(root: &Path) -> Result<(Catalog, Option<GitRepository>), String> {
        let directory = open_directory(root)
            .map_err(|error| format!("cannot open challenge root '{}': {error}", root.display()))?;
        if let Some(tracks) = git::discover(&directory, None, &CancellationToken::new())? {
            return Ok((tracks, Some(GitRepository(directory))));
        }
        let names = child_directories(&directory)
            .map_err(|error| format!("cannot scan challenge root '{}': {error}", root.display()))?;
        let mut snapshot = CatalogSnapshot::default();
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
            let metadata = file.metadata().map_err(|error| error.to_string())?;
            if !metadata.is_file() || metadata.nlink() != 1 {
                return Err(format!(
                    "'{}' must be a regular file without hard links",
                    path.display()
                ));
            }
            snapshot
                .add(&name, file, None, |path, limit| {
                    SourceFile::read(&child, path, limit)
                })
                .map_err(|error| format!("{}: {error}", path.display()))?;
        }
        Ok((snapshot.tracks, None))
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
            base,
            &project_root,
            &mut SnapshotBudget::default(),
            |path, limit| SourceFile::read(&directory, path, limit),
        )
    }

    fn snapshot(
        contract: &TaskBuildContract,
        base: &Path,
        project_root: &Path,
        budget: &mut SnapshotBudget,
        mut read: impl FnMut(&Path, u64) -> io::Result<SourceFile>,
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
                    let file = Arc::new(read(&path, limit).map_err(|error| {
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
            task.add_release_metadata(entry);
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
    fn new(contents: Vec<u8>, executable: bool) -> Self {
        Self {
            digest: Sha256::digest(&contents).into(),
            contents,
            executable,
        }
    }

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
        Ok(Self::new(contents, metadata.mode() & 0o111 != 0))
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
        if name == "." || name == ".." || name == ".git" {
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
    fn task_resources_are_scoped_and_only_sandbox_changes_version_the_task() {
        use serde_json::json;
        let project = repository();
        let root = project.path();
        let source = two_tasks();
        let original = load(root, &source).unwrap();
        let tasks = &original.inventory()["tasks"];
        let with = |line: &str| source.replacen("points = 37", &format!("points = 37\n{line}"), 1);
        let runner = load(root, &with("runner_limits = { cpu_percent = 50 }")).unwrap();
        assert_eq!(
            runner.inventory()["tasks"][0]["runner_limits"],
            json!({"cpu_percent":50})
        );
        assert_eq!(runner.inventory()["tasks"][0]["digest"], tasks[0]["digest"]);
        let sandbox = load(root, &with("sandbox_limits = { memory_mib = 256 }")).unwrap();
        assert_eq!(
            sandbox.inventory()["tasks"][0]["sandbox_limits"],
            json!({"memory_mib":256})
        );
        assert_ne!(
            sandbox.inventory()["tasks"][0]["digest"],
            tasks[0]["digest"]
        );
        assert_eq!(sandbox.inventory()["tasks"][1], tasks[1]);
        for invalid in [
            "runner_limits = {}",
            "runner_limits = { pids = 0 }",
            "runner_limits = { cpus = 1 }",
            "sandbox_limits = []",
            "sandbox_limits = { network = 1 }",
            "sandbox_limits = { memory_mib = 63 }",
        ] {
            assert!(
                TaskBuildContract::parse(&with(invalid)).is_err(),
                "{invalid}"
            );
        }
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

    fn discover_revision(root: &Path, revision: Option<&str>) -> Result<Catalog, String> {
        match revision {
            None => RangeSource::discover(root).map(|(tracks, _)| tracks),
            Some(id) => GitRepository(open_directory(root).map_err(|e| e.to_string())?)
                .at_revision(id, &CancellationToken::new()),
        }
    }

    fn fixture_git(root: &Path, args: &[&str]) -> String {
        let output = std::process::Command::new("git")
            .current_dir(root)
            .env_clear()
            .env("PATH", std::env::var_os("PATH").unwrap())
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .args([
                "-c",
                "user.name=Fixture",
                "-c",
                "user.email=fixture@example.invalid",
                "-c",
                "core.hooksPath=/dev/null",
            ])
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap().trim().to_owned()
    }

    fn commit(root: &Path) -> String {
        fixture_git(root, &["add", "."]);
        fixture_git(root, &["commit", "-qm", "fixture"]);
        fixture_git(root, &["rev-parse", "HEAD"])
    }

    #[tokio::test]
    async fn historical_release_reloads_only_the_published_selection_alongside_head() {
        use crate::TaskBuild;
        use crate::configured::ConfiguredTaskBuild;
        use crate::history::{Availability, Release};

        let project = repository();
        let root = project.path();
        let contract = root.join("private/challenge.toml");
        fs::write(&contract, two_tasks()).unwrap();
        let directory = ConfiguredTaskBuild::discover_worker(root, vec![1; 32]).unwrap();
        assert!(directory.history.is_none());
        let inventory = directory.current["test-range"].range_inventory().unwrap();
        let digest = inventory["tasks"][0]["digest"].as_str().unwrap();
        fixture_git(root, &["init", "-q"]);
        let first = commit(root);

        fs::write(&contract, two_tasks().replace("1.2.3", "1.2.4")).unwrap();
        let head = commit(root);
        fs::write(&contract, "uncommitted").unwrap();
        let catalog = ConfiguredTaskBuild::discover_worker(root, vec![1; 32]).unwrap();
        let loader = catalog.history.as_ref().unwrap();
        let current = &catalog.current["test-range"];
        assert_eq!(current.range_inventory().unwrap()["source_revision"], head);
        let release = |revision: &str, key: &str, digest: &str| {
            Arc::new(Release {
                track_key: "test-range".into(),
                source_revision: revision.into(),
                manifest_digest: "a".repeat(64),
                task_digests: BTreeMap::from([(key.into(), digest.into())]),
            })
        };
        let published = release(&first, "task-one", digest);
        let mut available = Availability::new(current.buildable());
        for _ in 0..2 {
            let old = published.load(loader).await.unwrap();
            let versions = published.selected_versions(&old).unwrap();
            assert_eq!(versions.len(), 1);
            assert_eq!(versions[0].task_key, "task-one");
            assert_eq!(versions[0].version, "1.2.3");
            available.add(Arc::clone(&published), versions);
        }
        assert_eq!(available.versions.len(), 3);
        assert_eq!(available.versions[0].version, "1.2.4");
        let route = &available.releases[&published.manifest_digest];
        let reloaded = route.load(loader).await.unwrap();
        assert_eq!(
            reloaded.range_inventory().unwrap()["source_revision"],
            first
        );
        for bad in [
            release(&first, "task-two", digest),
            release(&first, "task-one", &"0".repeat(64)),
            release(&head, "task-one", digest),
            release(&"f".repeat(40), "task-one", digest),
        ] {
            assert!(bad.load(loader).await.is_err());
        }
        assert_eq!(fixture_git(root, &["rev-parse", "HEAD"]), head);
        assert_eq!(fs::read_to_string(&contract).unwrap(), "uncommitted");

        // A catalog can drop the last current track and still serve its history.
        fs::remove_file(contract).unwrap();
        commit(root);
        let empty = ConfiguredTaskBuild::discover_worker(root, vec![1; 32]).unwrap();
        assert!(empty.current.is_empty());
        assert!(route.load(empty.history.as_ref().unwrap()).await.is_ok());
    }

    #[test]
    fn git_snapshots_pin_contract_inputs_and_modes_without_changing_the_checkout() {
        for format in ["sha1", "sha256"] {
            let project = repository();
            let root = project.path();
            let contract = root.join("private/challenge.toml");
            let input = root.join("private/tasks/src/app");
            fs::write(&contract, two_tasks()).unwrap();
            fs::write(&input, b"old\0$Format:%H$").unwrap();
            fs::set_permissions(&input, fs::Permissions::from_mode(0o755)).unwrap();
            fs::write(
                root.join(".gitattributes"),
                "private/tasks/src/app export-ignore\n",
            )
            .unwrap();
            let local = discover_revision(root, None).unwrap();
            let expected = local["test-range"].1.inventory();
            assert!(expected.get("source_revision").is_none());
            fixture_git(root, &["init", "-q", &format!("--object-format={format}")]);
            let unborn = discover_revision(root, None).unwrap();
            assert_eq!(unborn["test-range"].1.inventory(), expected);
            assert!(discover_revision(root, Some(&"a".repeat(40))).is_err());

            let first = commit(root);
            fs::write(&input, b"new").unwrap();
            fs::set_permissions(&input, fs::Permissions::from_mode(0o644)).unwrap();
            fs::write(
                &contract,
                two_tasks().replace("duration_seconds = 40", "duration_seconds = 50"),
            )
            .unwrap();
            let second = commit(root);
            fixture_git(root, &["replace", &first, &second]);
            fs::write(&input, b"uncommitted").unwrap();
            fs::write(&contract, "invalid worktree contract").unwrap();

            let head = discover_revision(root, None).unwrap();
            let latest = head["test-range"].1.inventory();
            assert_eq!(latest["source_revision"], second);
            assert_eq!(latest["duration_seconds"], 50);
            assert_ne!(latest["tasks"][0]["digest"], expected["tasks"][0]["digest"]);
            let old = discover_revision(root, Some(&first)).unwrap();
            let snapshot = &old["test-range"].1;
            let mut committed = expected.clone();
            committed["source_revision"] = first.into();
            assert_eq!(snapshot.inventory(), &committed);
            let dest = root.join("materialized");
            snapshot.materialize("task-one", &dest).unwrap();
            assert_eq!(fs::read(dest.join("src/app")).unwrap(), b"old\0$Format:%H$");
            assert_eq!(
                fs::metadata(dest.join("src/app")).unwrap().mode() & 0o777,
                0o700
            );
            assert_eq!(fs::read(input).unwrap(), b"uncommitted");
            assert_eq!(fixture_git(root, &["rev-parse", "HEAD"]), second);
        }
    }

    #[test]
    fn revision_is_an_exact_local_commit_of_the_catalog_repository() {
        let project = repository();
        let root = project.path();
        fixture_git(root, &["init", "-q"]);
        fs::write(root.join("private/challenge.toml"), two_tasks()).unwrap();
        let id = commit(root);
        let tree = fixture_git(root, &["rev-parse", "HEAD^{tree}"]);
        let blob = fixture_git(root, &["rev-parse", "HEAD:private/challenge.toml"]);
        for revision in [
            "",
            "HEAD",
            "refs/heads/main",
            &id[..12],
            &"A".repeat(40),
            &"a".repeat(40),
            &tree,
            &blob,
        ] {
            assert!(
                discover_revision(root, Some(revision)).is_err(),
                "{revision}"
            );
        }
        let nested = root.join("nested");
        fs::create_dir(&nested).unwrap();
        assert!(discover_revision(&nested, None).unwrap().is_empty());
        assert!(discover_revision(&nested, Some(&id)).is_err());
        let dot_git = nested.join(".git");
        fs::write(&dot_git, "gitdir: ../.git\n").unwrap();
        assert!(discover_revision(&nested, None).is_err());
        fs::remove_file(&dot_git).unwrap();
        symlink("../.git", &dot_git).unwrap();
        assert!(discover_revision(&nested, Some(&id)).is_err());
        fs::write(root.join(".git/objects/info/alternates"), "/unrelated\n").unwrap();
        assert!(discover_revision(root, Some(&id)).is_err());
    }

    #[test]
    fn unavailable_git_objects_cannot_remove_a_track_or_enable_a_worktree_fallback() {
        let project = repository();
        let root = project.path();
        fixture_git(root, &["init", "-q"]);
        fs::write(root.join("private/challenge.toml"), two_tasks()).unwrap();
        fs::create_dir(root.join("unrelated")).unwrap();
        fs::write(root.join("unrelated/notes"), b"unrelated").unwrap();
        let id = commit(root);
        let blob = fixture_git(root, &["rev-parse", "HEAD:private/challenge.toml"]);
        fixture_git(root, &["pack-refs", "--all"]);
        assert_eq!(discover_revision(root, None).unwrap().len(), 1);
        for object in [blob, id] {
            fs::remove_file(
                root.join(".git/objects")
                    .join(&object[..2])
                    .join(&object[2..]),
            )
            .unwrap();
            assert!(discover_revision(root, None).is_err());
        }
    }

    #[test]
    fn committed_links_missing_inputs_and_oversized_contracts_fail_closed() {
        let project = repository();
        let root = project.path();
        fixture_git(root, &["init", "-q"]);
        let contract = root.join("private/challenge.toml");
        fs::write(&contract, two_tasks()).unwrap();
        let initial = commit(root);
        let input = root.join("private/tasks/src/app");
        fs::remove_file(&input).unwrap();
        symlink("../other", &input).unwrap();
        commit(root);
        assert!(discover_revision(root, None).is_err());
        fs::remove_file(&input).unwrap();
        commit(root);
        fs::write(&input, b"only in the worktree").unwrap();
        assert!(discover_revision(root, None).is_err());
        fs::write(&contract, " ".repeat(crate::contract::MAX_RANGE_BYTES + 1)).unwrap();
        commit(root);
        assert!(discover_revision(root, None).is_err());
        fs::write(&contract, two_tasks()).unwrap();
        fixture_git(root, &["add", "."]);
        fixture_git(
            root,
            &[
                "update-index",
                "--add",
                "--cacheinfo",
                &format!("160000,{initial},submodule"),
            ],
        );
        fixture_git(root, &["commit", "-qm", "gitlink"]);
        assert!(discover_revision(root, None).is_err());
        assert!(discover_revision(root, Some(&initial)).is_ok());
    }
}
