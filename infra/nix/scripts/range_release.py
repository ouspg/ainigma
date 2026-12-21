"""Validate protected GitHub commits and resolve platform releases to Nix paths."""

import base64
import json
import os
import re
import subprocess
from contextlib import closing
from http.client import HTTPSConnection
from pathlib import Path

PUBLIC_REPO = "ouspg/ainigma"
REPO = os.environ.get("RANGE_REPOSITORY", PUBLIC_REPO)
PLATFORM_BRANCH = "range"
PLATFORM_JOBS = ("build", "promote")
REMOTE = f"https://github.com/{REPO}.git"
STATE = Path("/var/lib/ainigma-deployment")
SOURCE = STATE / "source.git"
STORE = re.compile(r"/nix/store/[0-9a-z]{32}-[a-zA-Z0-9+._?=-]+")
COMMIT = re.compile("[0-9a-f]{40}")


def run(*args, timeout=30, **kwargs):
    return subprocess.check_output(args, text=True, timeout=timeout, **kwargs).strip()


def token():
    if REPO == PUBLIC_REPO and "RANGE_CHALLENGE_ROOT" not in os.environ:
        return None
    value = (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "github").read_text().strip()
    if not re.fullmatch(r"[a-zA-Z0-9_]+", value):
        raise ValueError("Invalid GitHub credential")
    return value


def github(path):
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
            if response.status != 200:
                raise OSError(f"GitHub API returned HTTP {response.status}")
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


def approved(
    sha, *, workflow="rust.yml", branch=PLATFORM_BRANCH, required=PLATFORM_JOBS
):
    # Never substitute a previous successful run for a failed or pending rerun.
    runs = github(
        f"/actions/workflows/{workflow}/runs?event=push&branch={branch}&head_sha={sha}&per_page=1"
    )["workflow_runs"]
    if not runs or not succeeded(runs[0]):
        return False
    item = runs[0]
    if (
        item["path"] != f".github/workflows/{workflow}"
        or item["event"] != "push"
        or item["head_branch"] != branch
        or item["head_sha"] != sha
    ):
        return False
    jobs = github(
        f"/actions/runs/{int(item['id'])}/attempts/{int(item['run_attempt'])}/jobs"
    )
    passed = {job["name"] for job in jobs["jobs"] if succeeded(job)}
    return passed.issuperset(required)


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
    if authenticate and (credential := token()):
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
        f"{flake}#range-build-inputs",
        timeout=600,
    )
    return derivations(json.loads(result))
