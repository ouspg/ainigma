"""Validate protected GitHub commits and resolve platform releases to Nix paths."""

import base64
import hashlib
import json
import os
import re
import subprocess
import time
from contextlib import closing, contextmanager
from http.client import HTTPException, HTTPSConnection
from pathlib import Path
from tempfile import TemporaryDirectory

PUBLIC_REPO = "ouspg/ainigma"
REPO = os.environ.get("RANGE_REPOSITORY", PUBLIC_REPO)
PLATFORM_BRANCH = "range"
PLATFORM_JOBS = ("build", "promote-signed")
REMOTE = f"https://github.com/{REPO}.git"
STATE = Path("/var/lib/ainigma-deployment")
SOURCE = STATE / "source.git"
STORE = re.compile(r"/nix/store/[0-9a-z]{32}-[a-zA-Z0-9+._?=-]+")
COMMIT = re.compile("[0-9a-f]{40}")
MAX_CACHE_BYTES = 1024**3
ARTIFACT_REDIRECT = re.compile(
    r"https://(productionresultssa[0-9]+\.blob\.core\.windows\.net)(/[!-~]+)"
)


def run(*args, timeout=30, **kwargs):
    return subprocess.check_output(args, text=True, timeout=timeout, **kwargs).strip()


def cache_enabled():
    return os.environ.get("RANGE_CACHE_ENABLED") == "1"


def public_platform():
    return REPO == PUBLIC_REPO and "RANGE_CHALLENGE_ROOT" not in os.environ


def token():
    if public_platform() and not cache_enabled():
        return None
    value = (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "github").read_text().strip()
    if not re.fullmatch(r"[a-zA-Z0-9_]+", value):
        raise ValueError("Invalid GitHub credential")
    return value


@contextmanager
def github_response(path, *, expected=200):
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "ainigma-range-deploy",
    }
    if credential := token():
        headers["Authorization"] = f"Bearer {credential}"
    # A direct connection neither uses ambient proxies nor follows redirects.
    with closing(HTTPSConnection("api.github.com", timeout=15)) as api:
        api.request("GET", f"/repos/{REPO}{path}", headers=headers)
        with api.getresponse() as response:
            if response.status != expected:
                raise OSError(f"GitHub API returned HTTP {response.status}")
            yield response


def github(path):
    with github_response(path) as response:
        limit = 8 * 1024 * 1024
        body = response.read(limit + 1)
        if len(body) > limit:
            raise ValueError("Oversized GitHub API response")
        return json.loads(body)


def release(name=PLATFORM_BRANCH):
    branch = github(f"/branches/{name}")
    sha = branch["commit"]["sha"]
    if (
        branch["name"] != name
        or branch["protected"] is not True
        or not COMMIT.fullmatch(sha)
    ):
        raise ValueError(f"Expected protected {name} branch")
    return sha


def succeeded(result):
    return result["status"] == "completed" and result["conclusion"] == "success"


def positive_integer(value):
    return type(value) is int and value > 0


def approved_run(
    sha, *, workflow="rust.yml", branch=PLATFORM_BRANCH, required=PLATFORM_JOBS
) -> tuple[int, int] | None:
    if not COMMIT.fullmatch(sha):
        return None
    # Never substitute a previous successful run for a failed or pending rerun.
    runs = github(
        f"/actions/workflows/{workflow}/runs?event=push&branch={branch}&head_sha={sha}&per_page=1"
    )["workflow_runs"]
    if not runs or not succeeded(runs[0]):
        return None
    item = runs[0]
    run_id, attempt = item["id"], item["run_attempt"]
    if (
        not positive_integer(run_id)
        or not positive_integer(attempt)
        or item["path"] != f".github/workflows/{workflow}"
        or item["event"] != "push"
        or item["head_branch"] != branch
        or item["head_sha"] != sha
    ):
        return None
    jobs = github(f"/actions/runs/{run_id}/attempts/{attempt}/jobs")
    passed = {job["name"] for job in jobs["jobs"] if succeeded(job)}
    return (run_id, attempt) if passed.issuperset(required) else None


def approved(sha, **criteria):
    return approved_run(sha, **criteria) is not None


def cache_artifact(sha):
    approved_push = approved_run(sha)
    if approved_push is None:
        raise ValueError("No approved GitHub run for cache")
    run_id, attempt = approved_push
    name = f"range-cache-{sha}-{attempt}"
    result = github(f"/actions/runs/{run_id}/artifacts?name={name}&per_page=2")
    if result["total_count"] != 1 or len(result["artifacts"]) != 1:
        raise ValueError("Expected one GitHub cache artifact")
    artifact = result["artifacts"][0]
    if "workflow_run" in artifact:
        source = artifact["workflow_run"]
        if source["id"] != run_id or source["head_sha"] != sha:
            raise ValueError("Unexpected GitHub cache source")
    artifact_id, size = artifact["id"], artifact["size_in_bytes"]
    digest = artifact.get("digest")
    if (
        artifact["name"] != name
        or artifact["expired"] is not False
        or not positive_integer(artifact_id)
        or not positive_integer(size)
        or size > MAX_CACHE_BYTES
        or not isinstance(digest, str)
        or not re.fullmatch("sha256:[0-9a-f]{64}", digest)
    ):
        raise ValueError("Invalid GitHub cache artifact")
    return artifact_id, size, digest


@contextmanager
def cache_response(artifact_id):
    endpoint = f"/actions/artifacts/{artifact_id}/zip"
    try:
        with github_response(endpoint, expected=302) as api:
            redirect = ARTIFACT_REDIRECT.fullmatch(api.getheader("Location", ""))
        if not redirect:
            raise ValueError("Unexpected GitHub artifact redirect")

        # Follow one signed redirect without forwarding GitHub credentials.
        host, target = redirect.groups()
        with closing(HTTPSConnection(host, timeout=30)) as blob:
            blob.request("GET", target)
            with blob.getresponse() as response:
                if response.status != 200:
                    raise OSError(f"GitHub cache returned HTTP {response.status}")
                yield response
    except HTTPException:
        # HTTP protocol errors can include the signed request target.
        raise OSError("Invalid GitHub cache response") from None


def download_cache(sha, destination: Path):
    artifact_id, remaining, digest = cache_artifact(sha)
    with TemporaryDirectory(dir=destination.parent) as directory:
        path = Path(directory) / "cache.zip"
        checksum = hashlib.sha256()
        deadline = time.monotonic() + 600
        with cache_response(artifact_id) as response, path.open("xb") as archive:
            while chunk := response.read1(min(1024**2, remaining + 1)):
                if time.monotonic() > deadline:
                    raise TimeoutError("GitHub cache download timed out")
                remaining -= len(chunk)
                if remaining < 0:
                    raise ValueError("Oversized GitHub cache download")
                archive.write(chunk)
                checksum.update(chunk)
        if remaining or f"sha256:{checksum.hexdigest()}" != digest:
            raise ValueError("GitHub cache size or digest mismatch")
        path.replace(destination)


def git_environment(*, authenticate=False):
    # Never inherit Git tracing, credential helpers or an ambient auth header.
    env = {
        key: os.environ[key]
        for key in ("PATH", "SSL_CERT_FILE", "GIT_ALLOW_PROTOCOL")
        if key in os.environ
    }
    env.update(
        HOME="/var/empty",
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_TERMINAL_PROMPT="0",
    )
    # Public Git fetches do not need the platform's Actions API credential.
    if authenticate and not public_platform() and (credential := token()):
        auth = base64.b64encode(f"x-access-token:{credential}".encode()).decode()
        env.update(
            GIT_CONFIG_COUNT="1",
            GIT_CONFIG_KEY_0=f"http.{REMOTE}.extraHeader",
            GIT_CONFIG_VALUE_0=f"Authorization: Basic {auth}",
        )
    return env


def git(repo, *args, authenticate=False, timeout=30):
    return run(
        "git",
        "--no-replace-objects",
        f"--git-dir={repo}",
        "-c",
        "core.hooksPath=/dev/null",
        "-c",
        "core.fsync=committed",
        *args,
        env=git_environment(authenticate=authenticate),
        timeout=timeout,
    )


def fetch_ref(repo, branch, ref, sha, *options):
    git(
        repo,
        "-c",
        "http.followRedirects=false",
        "-c",
        "fetch.fsckObjects=true",
        # Keep Git maintenance inside the deployment lock and fetch timeout.
        "-c",
        "gc.autoDetach=false",
        "fetch",
        "--no-tags",
        "--no-recurse-submodules",
        "--no-write-fetch-head",
        *options,
        REMOTE,
        f"refs/heads/{branch}:{ref}",
        authenticate=True,
        timeout=300,
    )
    if git(repo, "rev-parse", "--verify", ref) != sha:
        raise ValueError(f"{branch} changed during fetch")


def fetch(sha):
    if not SOURCE.exists():
        git(SOURCE, "init", "--bare", f"--initial-branch={PLATFORM_BRANCH}")
    fetch_ref(SOURCE, PLATFORM_BRANCH, f"refs/heads/{PLATFORM_BRANCH}", sha)


def recent_history(tip):
    # Bound both the Git walk and the Actions search. Only follow the protected
    # branch's mainline, never commits introduced through a merge's other parent.
    return git(SOURCE, "rev-list", "--first-parent", "--max-count=100", tip).splitlines()


def on_branch(sha, tip):
    if git(SOURCE, "rev-parse", "--verify", f"refs/heads/{PLATFORM_BRANCH}") != tip:
        fetch(tip)
    return sha in recent_history(tip)


def ancestor_candidates(tip, floor):
    history = recent_history(tip)
    if floor not in history:
        return []
    ancestors = history[1 : history.index(floor)]
    if not ancestors:
        return [floor]
    # Discovery only. Git order wins over run timestamps, and the caller must
    # still authorize the exact latest attempt and jobs before using its code.
    runs = github(
        f"/actions/workflows/rust.yml/runs?event=push&branch={PLATFORM_BRANCH}&per_page=100"
    )["workflow_runs"]
    latest = {}
    for item in runs:
        latest.setdefault(item["head_sha"], item)
    # A green workflow may have skipped promotion. Limit exact approval
    # lookups per poll. The floor is only eligible for a build retry.
    green = [sha for sha in ancestors if sha in latest and succeeded(latest[sha])]
    return (green + [floor])[:3]


def derivations(document):
    result = {}
    for name, drv in document.get("derivations", document).items():
        path = str(Path("/nix/store") / name)
        out = str(Path("/nix/store") / drv["outputs"]["out"]["path"])
        if (
            not STORE.fullmatch(path)
            or not path.endswith(".drv")
            or not STORE.fullmatch(out)
            or drv["env"]["out"] != out
            or drv["system"] != "x86_64-linux"
        ):
            raise ValueError("Unexpected Nix derivation")
        suffix = out.split("-", 1)[1]
        if suffix == "range-build-inputs":
            key = "inputs"
        elif suffix.startswith("nixos-system-ainigma-range-"):
            key = "system"
        else:
            raise ValueError("Unexpected Nix output")
        if key in result:
            raise ValueError("Duplicate Nix output")
        result[key] = (path, out)
    if result.keys() != {"system", "inputs"}:
        raise ValueError("Incomplete Nix evaluation")
    return result


def evaluate(sha):
    flake = f"git+{SOURCE.as_uri()}?ref={PLATFORM_BRANCH}&rev={sha}"
    inputs = "range-release-inputs" if cache_enabled() else "range-build-inputs"
    result = run(
        "nix",
        "derivation",
        "show",
        "--no-update-lock-file",
        "--no-write-lock-file",
        "--no-accept-flake-config",
        "--option",
        "allow-import-from-derivation",
        "false",
        f"{flake}#nixosConfigurations.ainigma-range.config.system.build.toplevel",
        f"{flake}#{inputs}",
        timeout=600,
    )
    return derivations(json.loads(result))
