use super::*;
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    sync::{Arc, Mutex},
};

#[derive(Default)]
struct FakeState {
    containers: HashMap<String, Value>,
    mounted: HashSet<String>,
    read_only: HashSet<PathBuf>,
    downloaded: HashSet<String>,
    calls: Vec<Vec<String>>,
    fail_unmount: bool,
    fail_bind: bool,
}

#[derive(Clone)]
struct FakeHost {
    state: Arc<Mutex<FakeState>>,
    source: PathBuf,
}

impl Host for FakeHost {
    fn run(&self, args: &[&str], _: Duration) -> Result<CommandOutput> {
        let mut s = self.state.lock().unwrap();
        s.calls.push(args.iter().map(|s| (*s).to_owned()).collect());
        let mut code = 0;
        let stdout = match args {
            ["container", "exists", name] => {
                code = if s.containers.contains_key(*name) {
                    0
                } else {
                    1
                };
                String::new()
            }
            ["container", "inspect", name] => json!([s.containers[*name]]).to_string(),
            ["image", "exists", reference] => {
                code = if s.downloaded.contains(*reference) {
                    0
                } else {
                    1
                };
                String::new()
            }
            ["pull", ..] => {
                s.downloaded.insert(args.last().unwrap().to_string());
                "image-id".into()
            }
            ["create", ..] => {
                let name = args.windows(2).find(|v| v[0] == "--name").unwrap()[1];
                let labels: BTreeMap<_, _> = args
                    .windows(2)
                    .filter(|v| v[0] == "--label")
                    .map(|v| {
                        let (k, v) = v[1].split_once('=').unwrap();
                        (k.to_owned(), v.to_owned())
                    })
                    .collect();
                let id = key(name);
                assert!(
                    !s.containers.contains_key(name),
                    "duplicate container creation"
                );
                s.containers.insert(name.into(), json!({"Id":id,"Image":"image-id","Config":{"Labels":labels},"State":{"Status":"created"}}));
                id
            }
            ["image", "inspect", "image-id"] => json!([{"Config": {
                "Entrypoint": ["/nix/store/entry/bin/server"], "Cmd": ["--listen", "31337"],
                "Env": ["A=x=y", "EMPTY="], "WorkingDir":"/work", "User":"1000:1000"
            }}])
            .to_string(),
            ["mount", "--format", "json"] => Value::Array(
                s.mounted
                    .iter()
                    .map(|id| json!({"id":id,"Names":["holder"],"mountpoint":self.source}))
                    .collect(),
            )
            .to_string(),
            ["mount", id] => {
                assert!(
                    s.mounted.insert(id.to_string()),
                    "mount reference count would leak"
                );
                self.source.display().to_string()
            }
            ["unmount", id] => {
                s.mounted.remove(*id);
                String::new()
            }
            ["rm", id] => {
                s.containers.retain(|_, c| c["Id"] != *id);
                String::new()
            }
            other => panic!("unexpected Podman command: {other:?}"),
        };
        Ok(CommandOutput {
            code,
            stdout,
            stderr: String::new(),
        })
    }
    fn mount_readonly(&self, _: &Path, target: &Path) -> Result<()> {
        let mut state = self.state.lock().unwrap();
        if state.fail_bind {
            return Err(WorkerError::Image("injected bind failure".into()));
        }
        state.read_only.insert(target.to_path_buf());
        Ok(())
    }
    fn unmount(&self, target: &Path) -> Result<()> {
        let mut state = self.state.lock().unwrap();
        if state.fail_unmount {
            return Err(WorkerError::Image("injected busy mount".into()));
        }
        state.read_only.remove(target);
        Ok(())
    }
}

fn fixture() -> (tempfile::TempDir, Store<FakeHost>, String) {
    let temp = tempfile::tempdir().unwrap();
    let source = temp.path().join("podman-rootfs");
    fs::create_dir(&source).unwrap();
    let host = FakeHost {
        source,
        state: Arc::new(Mutex::new(FakeState::default())),
    };
    let store = Store {
        root: temp.path().join("worker-cache"),
        host,
    };
    (
        temp,
        store,
        format!("registry.example/team/app@sha256:{}", "a".repeat(64)),
    )
}

#[test]
fn repeated_preparation_and_worker_restart_reuse_the_holder_and_mount() {
    let (_temp, store, reference) = fixture();
    let id = InstanceId::from("vm-recovery");
    let image = store.prepare(&id, &reference).unwrap();
    let launch = image.launch.as_ref().unwrap();
    assert_eq!(
        launch.command,
        ["/nix/store/entry/bin/server", "--listen", "31337"]
    );
    assert_eq!(
        launch.env,
        [("A".into(), "x=y".into()), ("EMPTY".into(), "".into())]
    );
    assert_eq!(launch.workdir.as_deref(), Some("/work"));
    assert_eq!(launch.user.as_deref(), Some("1000:1000"));
    let restarted = Store {
        root: store.root.clone(),
        host: store.host.clone(),
    };
    let again = restarted.prepare(&id, &reference).unwrap();
    assert_eq!(image.reference, again.reference);
    let state = store.host.state.lock().unwrap();
    for operation in ["pull", "create"] {
        assert_eq!(state.calls.iter().filter(|v| v[0] == operation).count(), 1);
    }
    assert_eq!(state.mounted.len(), 1);
    assert_eq!(state.read_only.len(), 2);
    assert!(
        !state
            .calls
            .iter()
            .any(|v| v[0] == "export" || v[0] == "start")
    );
}

#[test]
fn concurrent_instances_retain_independent_mounts_over_cached_images() {
    let (_temp, store, reference) = fixture();
    let store = Arc::new(store);
    thread::scope(|scope| {
        let a = scope.spawn(|| {
            store
                .prepare(&InstanceId::from("vm-a"), &reference)
                .unwrap()
        });
        let b = scope.spawn(|| {
            store
                .prepare(&InstanceId::from("vm-b"), &reference)
                .unwrap()
        });
        assert_ne!(
            a.join().unwrap().packed_layers_dir,
            b.join().unwrap().packed_layers_dir
        );
    });
    store
        .release(&InstanceId::from("vm-a"), &reference)
        .unwrap();
    let state = store.host.state.lock().unwrap();
    assert_eq!(state.downloaded.len(), 1);
    assert_eq!(
        state.calls.iter().filter(|args| args[0] == "pull").count(),
        1
    );
    assert_eq!(state.containers.len(), 1);
    assert_eq!(state.mounted.len(), 1);
    assert_eq!(state.read_only.len(), 2);
}

#[test]
fn busy_mount_retains_holder_and_cleanup_can_be_retried() {
    let (_temp, store, reference) = fixture();
    let id = InstanceId::from("vm-cleanup");
    store.prepare(&id, &reference).unwrap();
    store.host.state.lock().unwrap().fail_unmount = true;
    assert!(store.release(&id, &reference).is_err());
    assert_eq!(store.host.state.lock().unwrap().containers.len(), 1);
    store.host.state.lock().unwrap().fail_unmount = false;
    store.release(&id, &reference).unwrap();
    store.release(&id, &reference).unwrap();
    let state = store.host.state.lock().unwrap();
    assert!(state.containers.is_empty());
    assert!(state.read_only.is_empty());
    assert!(state.mounted.is_empty());
    assert_eq!(state.downloaded.len(), 1, "shared image cache is retained");
}

#[test]
fn failed_preparation_leaves_identifiable_resources_for_cleanup() {
    let (_temp, store, reference) = fixture();
    let id = InstanceId::from("vm-failed");
    store.host.state.lock().unwrap().fail_bind = true;
    assert!(store.prepare(&id, &reference).is_err());
    assert_eq!(store.host.state.lock().unwrap().containers.len(), 1);
    store.release(&id, &reference).unwrap();
    assert!(store.host.state.lock().unwrap().containers.is_empty());
}

#[test]
fn foreign_container_is_never_reused_or_removed() {
    let (_temp, store, reference) = fixture();
    let id = InstanceId::from("vm-foreign");
    store.prepare(&id, &reference).unwrap();
    store
        .host
        .state
        .lock()
        .unwrap()
        .containers
        .values_mut()
        .next()
        .unwrap()["Config"]["Labels"][OWNER] = json!("someone-else");
    assert!(store.prepare(&id, &reference).is_err());
    assert!(store.release(&id, &reference).is_err());
    let state = store.host.state.lock().unwrap();
    assert_eq!(state.mounted.len(), 1);
    assert_eq!(state.read_only.len(), 2);
}

#[test]
fn command_timeout_kills_and_reaps_the_child() {
    let mut command = Command::new("/bin/sleep");
    command.arg("10");
    let start = Instant::now();
    assert!(run_command(command, Duration::from_millis(50)).is_err());
    assert!(start.elapsed() < Duration::from_secs(2));
}

#[cfg(target_os = "linux")]
#[test]
#[ignore = "requires local Podman, mount privileges, and AINIGMA_PODMAN_TEST_IMAGE pinned by digest"]
fn real_podman_mount_is_read_only_and_recoverable() {
    let reference = std::env::var("AINIGMA_PODMAN_TEST_IMAGE").expect("pinned test image");
    validate_oci_reference(&reference).expect("valid digest-pinned test image");
    // Never recursively drop a temporary directory while it might still
    // contain a mount after a failed assertion or failed cleanup.
    let root = tempfile::tempdir().unwrap().keep();
    let id = InstanceId::from(format!("podman-smoke-{}", std::process::id()));
    let store = Store {
        root: root.join("cache"),
        host: SystemHost,
    };
    let result = (|| -> Result<()> {
        let first = store.prepare(&id, &reference)?;
        let again = store.prepare(&id, &reference)?;
        if first.packed_layers_dir != again.packed_layers_dir {
            return Err(WorkerError::Image(
                "repeated preparation changed the mount".into(),
            ));
        }
        for target in [
            &first.packed_layers_dir,
            &first.packed_layers_dir.join("rootfs"),
        ] {
            match fs::write(target.join("ainigma-readonly-probe"), b"test") {
                Err(error) if error.raw_os_error() == Some(libc::EROFS) => {}
                other => {
                    return Err(WorkerError::Image(format!(
                        "expected read-only mount: {other:?}"
                    )));
                }
            }
        }
        Ok(())
    })();
    let cleanup = store.release(&id, &reference);
    result.expect("real Podman preparation/read-only verification");
    cleanup.expect("cleanup real Podman holder");
    fs::remove_dir_all(root).unwrap();
}
