"""Development Cargo entry point. Crane builds never invoke this script."""

import fcntl
import hashlib
import os
import shutil
import stat
import subprocess
import sys
import time
import tomllib
from pathlib import Path

GIB = 1024**3
MAX_AGE = 7 * 86400
CHECK_INTERVAL = 300
MIN_FREE = 2 * GIB
FREE_TARGET = 3 * GIB


def fail(message):
    raise SystemExit(f"ainigma cargo: {message}")


def check_arguments(args, target):
    source = Path.cwd()
    # Preserve the arguments passed to test binaries, rustc and cargo run.
    flags = iter(args)
    for arg in flags:
        if arg == "--":
            break
        flag, equals, value = arg.partition("=")
        if flag not in ("--target-dir", "--build-dir", "--config", "--manifest-path"):
            continue
        if not equals:
            value = next(flags, "")
        if flag == "--manifest-path":
            source = Path(value).resolve().parent
            continue
        if flag != "--config":
            if value != str(target):
                fail(f"{flag} must use {target}")
            continue
        # Check both spelling forms. A path can include further overrides,
        # so only accept self-contained config files or inline settings.
        try:
            if Path(value).is_file():
                with Path(value).open("rb") as file:
                    config = tomllib.load(file)
            else:
                config = tomllib.loads(value)
        except (OSError, ValueError):
            fail("cannot verify Cargo config")
        build = config.get("build", {})
        if "include" in config or not isinstance(build, dict) or "rustc-workspace-wrapper" in build:
            fail("cannot verify Cargo directory settings")
        for key in ("target-dir", "build-dir"):
            if key in build and build[key] != str(target):
                fail(f"build.{key} must use {target}")
    return source


def workspace_root(cargo, source):
    result = subprocess.run(
        [cargo, "locate-project", "--workspace", "--message-format", "plain"],
        cwd=source,
        check=False,
        capture_output=True,
        timeout=10,
    )
    # Commands such as cargo new also work outside an existing workspace.
    if result.returncode == 0:
        return Path(os.fsdecode(result.stdout.rstrip(b"\n"))).parent
    return source


def workspace_wrapper(home, key):
    # Cargo hashes the wrapper path. env forwards the rustc command unchanged.
    link = directory(directory(home / "wrappers") / key) / "env"
    try:
        link.symlink_to("/usr/bin/env")
    except FileExistsError:
        if not link.is_symlink() or link.readlink() != Path("/usr/bin/env"):
            fail(f"unexpected workspace wrapper at {link}")
    os.environ["RUSTC_WORKSPACE_WRAPPER"] = str(link)


def directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        fail(f"expected a private, owned cache directory at {path}")
    return path


def allocated(path):
    result = subprocess.check_output(["du", "-sk", str(path)], timeout=30)
    return int(result.split()[0]) * 1024


def open_stamp(path, flags):
    return os.open(path, flags | os.O_NOFOLLOW, 0o600)


def acquire_lease(lock, mode):
    deadline = time.monotonic() + 600
    while True:
        try:
            fcntl.flock(lock, mode | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            if time.monotonic() >= deadline:
                fail("timed out waiting for an active Rust build or cache maintenance")
            time.sleep(0.1)


def candidates(target, pressure):
    # Only Cargo's disposable session directories and singly linked
    # artifacts qualify. Keep published binaries, fingerprints and registries.
    directories = ("incremental", "deps") if pressure else ("incremental",)
    for path, dirs, _ in os.walk(target):
        if ".fingerprint" not in dirs:
            continue
        dirs.clear()
        for name in directories:
            base = Path(path) / name
            if base.is_symlink() or not base.is_dir():
                continue
            for entry in base.iterdir():
                info = entry.lstat()
                if name == "incremental" and stat.S_ISDIR(info.st_mode):
                    yield (0, info.st_mtime, entry, 0)
                elif (
                    name == "deps"
                    and stat.S_ISREG(info.st_mode)
                    and info.st_nlink == 1
                    and entry.suffix in (".rlib", ".rmeta", ".so", ".dylib", "")
                ):
                    yield (1, max(info.st_mtime, info.st_atime), entry, info.st_blocks * 512)


def collect(root, limit, *, force=False):
    free = shutil.disk_usage(root).free
    emergency = free < MIN_FREE
    # Avoid walking thousands of files on a warm check or test loop. Always
    # recheck on disk pressure, a changed budget or explicit maintenance.
    stamp = root / "last-check"
    if not force and not emergency:
        try:
            with open(stamp, opener=open_stamp) as file:
                elapsed = time.time() - os.fstat(file.fileno()).st_mtime
                if 0 <= elapsed < CHECK_INTERVAL and file.read(32) == str(limit):
                    return
        except FileNotFoundError:
            pass
    used = allocated(root)
    # Separate the emergency trigger from its recovery target. Otherwise the
    # next build can evict dependencies it just rebuilt to reach that target.
    needed = max(
        used - limit * 3 // 4 if used > limit else 0,
        FREE_TARGET - free if emergency else 0,
    )
    cutoff = time.time() - MAX_AGE
    reclaimed = 0
    for dependency, accessed, path, size in sorted(candidates(root / "target", needed > 0)):
        if reclaimed >= needed and (dependency or accessed >= cutoff):
            break
        if dependency:
            path.unlink()
        else:
            size = allocated(path)
            shutil.rmtree(path)
        reclaimed += size
    if reclaimed:
        print(f"ainigma cargo: reclaimed {reclaimed / 1024**2:.1f} MiB", file=sys.stderr)
    if reclaimed < needed:
        print(
            "ainigma cargo: cache pressure remains after pruning build artifacts", file=sys.stderr
        )
    with open(stamp, "w", opener=open_stamp) as file:
        file.write(str(limit))


def main(root, cargo, args):
    target = root / "target"
    home = root / "cargo"
    for key, path in {
        "AINIGMA_RUST_CACHE": root,
        "CARGO_HOME": home,
        "CARGO_TARGET_DIR": target,
        "CARGO_BUILD_TARGET_DIR": target,
        "CARGO_BUILD_BUILD_DIR": target,
    }.items():
        if os.environ.get(key, str(path)) != str(path):
            fail(f"{key} must use {path}")
        os.environ[key] = str(path)
    source = check_arguments(args, target)
    limit = os.environ.get("AINIGMA_DEV_TARGET_LIMIT_GIB", "8")
    if not limit.isdecimal() or len(limit) > 5 or not 1 <= int(limit) <= 65536:
        fail("AINIGMA_DEV_TARGET_LIMIT_GIB must be between 1 and 65536")
    limit = int(limit) * GIB
    if not root.is_absolute() or root.resolve() != root:
        fail("use a canonical, absolute cache root without symlinks")
    root.parent.mkdir(parents=True, exist_ok=True)
    directory(root)
    directory(target)
    directory(home)
    locks = directory(root / "locks")
    with (locks / "usage").open("a") as lock:
        if args == ["ainigma-cache"]:
            acquire_lease(lock, fcntl.LOCK_EX)
            collect(root, limit, force=True)
            return
        # Never wait for another build just to collect. Hold a shared lease
        # through exec so a subsequent collector also sees active compilers.
        if not args or args[0] not in ("-V", "--version", "version", "fmt", "metadata", "help"):
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                collect(root, limit)
        acquire_lease(lock, fcntl.LOCK_SH)
        # Salt only workspace fingerprints. Clippy substitutes its own rustc
        # wrapper and tracks CLIPPY_CONF_DIR separately in its dependency info.
        workspace = workspace_root(cargo, source)
        key = hashlib.sha256(os.fsencode(workspace)).hexdigest()[:24]
        os.environ.setdefault("CLIPPY_CONF_DIR", str(workspace))
        workspace_wrapper(home, key)
        if args == ["ainigma-workspace"]:
            (home / "registry").mkdir(exist_ok=True)
            print(key)
            return
        os.set_inheritable(lock.fileno(), True)
        os.execv(cargo, [cargo, *args])


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2], sys.argv[3:])
