//! Bounded Podman command execution shared by both runtime backends.

use crate::{Result, WorkerError};
use std::io::Read;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::thread;
use std::time::{Duration, Instant};

const MAX_OUTPUT_BYTES: usize = 1024 * 1024;

#[derive(Debug)]
pub(crate) struct CommandOutput {
    pub(crate) code: i32,
    pub(crate) stdout: String,
    pub(crate) stderr: String,
}

impl CommandOutput {
    pub(crate) fn success(self, operation: &str) -> Result<String> {
        if self.code == 0 {
            Ok(self.stdout)
        } else {
            Err(WorkerError::SandboxRuntime {
                runtime: "Podman",
                detail: format!("{operation} exited {}: {}", self.code, self.stderr.trim()),
            })
        }
    }
}

fn podman_command(args: &[&str]) -> Command {
    let mut command = Command::new("podman");
    // The build selects the endpoint. Environment variables must never
    // redirect worker-owned lifecycle state to another Podman store.
    command
        .env_remove("CONTAINER_HOST")
        .env_remove("CONTAINER_CONNECTION");
    if super::DEV_PODMAN {
        command.args(["--remote", "--url", "unix:///run/ainigma-dev/podman.sock"]);
    } else {
        command.arg("--remote=false");
    }
    command.args(args);
    command
}

pub(crate) fn run_podman(args: &[&str], timeout: Duration) -> Result<CommandOutput> {
    run_command(podman_command(args), timeout, &args.join(" "))
}

fn run_command(mut command: Command, timeout: Duration, operation: &str) -> Result<CommandOutput> {
    use std::os::unix::process::CommandExt;
    command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0);
    #[cfg(target_os = "linux")]
    unsafe {
        command.pre_exec(|| {
            // Do not leave an untracked pull/create command racing the next
            // worker process after this one dies.
            let parent = libc::getppid();
            if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            if libc::getppid() != parent || parent == 1 {
                return Err(std::io::Error::other("worker exited"));
            }
            Ok(())
        });
    }
    let mut child = command.spawn()?;
    let overflow = Arc::new(AtomicBool::new(false));
    let stdout = capture(
        child.stdout.take().expect("stdout was configured as piped"),
        Arc::clone(&overflow),
    );
    let stderr = capture(
        child.stderr.take().expect("stderr was configured as piped"),
        Arc::clone(&overflow),
    );
    let deadline = Instant::now() + timeout;
    let outcome: std::result::Result<ExitStatus, String> = loop {
        if overflow.load(Ordering::Acquire) {
            terminate(&mut child);
            break Err("command output exceeded 1 MiB".into());
        }
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(25)),
            result => {
                terminate(&mut child);
                break Err(match result {
                    Err(error) => format!("process wait failed: {error}"),
                    _ => format!("podman {operation} exceeded {}s", timeout.as_secs()),
                });
            }
        }
    };
    let stdout = stdout
        .join()
        .map_err(|_| podman_command_error("stdout capture thread panicked"))??;
    let stderr = stderr
        .join()
        .map_err(|_| podman_command_error("stderr capture thread panicked"))??;
    if overflow.load(Ordering::Acquire) {
        return Err(podman_command_error("command output exceeded 1 MiB"));
    }
    let status = outcome.map_err(podman_command_error)?;
    fn decode(bytes: Vec<u8>) -> Result<String> {
        String::from_utf8(bytes).map_err(|error| WorkerError::SandboxRuntime {
            runtime: "Podman",
            detail: format!("command output was not UTF-8: {error}"),
        })
    }
    Ok(CommandOutput {
        code: status.code().unwrap_or(-1),
        stdout: decode(stdout)?,
        stderr: decode(stderr)?,
    })
}

fn capture<R: Read + Send + 'static>(
    mut reader: R,
    overflow: Arc<AtomicBool>,
) -> thread::JoinHandle<std::io::Result<Vec<u8>>> {
    thread::spawn(move || {
        let mut output = Vec::new();
        let mut chunk = [0_u8; 8192];
        loop {
            let count = reader.read(&mut chunk)?;
            if count == 0 {
                return Ok(output);
            }
            let remaining = MAX_OUTPUT_BYTES.saturating_sub(output.len());
            output.extend_from_slice(&chunk[..count.min(remaining)]);
            if count > remaining {
                overflow.store(true, Ordering::Release);
            }
        }
    })
}

fn terminate(child: &mut Child) {
    unsafe {
        libc::kill(-(child.id() as i32), libc::SIGKILL);
    }
    let _ = child.kill();
    let _ = child.wait();
}

fn podman_command_error(detail: impl Into<String>) -> WorkerError {
    WorkerError::SandboxRuntime {
        runtime: "Podman",
        detail: detail.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn podman_endpoint_is_fixed_at_build_time() {
        let command = podman_command(&["container", "ls"]);
        let args = command.get_args().collect::<Vec<_>>();
        if cfg!(all(feature = "dev-podman", not(feature = "smolvm"))) {
            assert_eq!(
                args,
                [
                    "--remote",
                    "--url",
                    "unix:///run/ainigma-dev/podman.sock",
                    "container",
                    "ls"
                ]
            );
        } else {
            assert_eq!(args, ["--remote=false", "container", "ls"]);
        }
        for key in ["CONTAINER_HOST", "CONTAINER_CONNECTION"] {
            assert!(
                command
                    .get_envs()
                    .any(|(name, value)| name == key && value.is_none())
            );
        }
    }

    #[test]
    fn command_timeout_kills_and_reaps_the_process_group() {
        let mut command = Command::new("sleep");
        command.arg("10");
        let start = Instant::now();
        let error = run_command(command, Duration::from_millis(50), "sleep 10")
            .expect_err("child should time out");
        assert!(error.to_string().contains("exceeded"));
        assert!(start.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn command_output_is_bounded_while_the_process_runs() {
        let command = Command::new("yes");
        let start = Instant::now();
        let error =
            run_command(command, Duration::from_secs(2), "yes").expect_err("output must be capped");
        assert!(error.to_string().contains("output exceeded 1 MiB"));
        assert!(start.elapsed() < Duration::from_secs(2));
    }
}
