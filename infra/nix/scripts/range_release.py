"""Validate protected GitHub commits and resolve platform releases to Nix paths."""

import base64
import json
import os
import re
import subprocess
from pathlib import Path
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

REPO = os.environ.get("RANGE_REPOSITORY", "ouspg/ainigma")
REMOTE = f"https://github.com/{REPO}.git"
STATE = Path("/var/lib/ainigma-deployment")
SOURCE = STATE / "source.git"
STORE = re.compile(r"/nix/store/[0-9a-z]{32}-[a-zA-Z0-9+._?=-]+")


def run(*args, timeout=30, **kwargs):
    return subprocess.run(
        args, check=True, stdout=subprocess.PIPE, text=True, timeout=timeout, **kwargs
    ).stdout.strip()


def token():
    value = (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "github").read_text().strip()
    if not re.fullmatch(r"[a-zA-Z0-9_]+", value):
        raise ValueError("Invalid GitHub credential")
    return value


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def github(path):
    request = Request(
        f"https://api.github.com/repos/{REPO}{path}",
        headers={
            "Authorization": f"Bearer {token()}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "ainigma-range-deploy",
        },
    )
    with build_opener(ProxyHandler({}), NoRedirect).open(
        request, timeout=15
    ) as response:
        return json.loads(response.read(8 * 1024 * 1024))


def release(name="range-release"):
    branch = github(f"/branches/{name}")
    sha = branch["commit"]["sha"]
    if (
        branch["name"] != name
        or branch["protected"] is not True
        or not re.fullmatch("[0-9a-f]{40}", sha)
    ):
        raise ValueError(f"Expected protected {name} branch")
    return sha


def approved(sha, *, workflow="rust.yml", branch="range", job="promote"):
    runs = github(
        f"/actions/workflows/{workflow}/runs?event=push&branch={branch}&head_sha={sha}"
    )
    # Never substitute a previous successful run for a failed or pending rerun.
    if not runs["workflow_runs"]:
        return False
    item = runs["workflow_runs"][0]
    if (
        item["event"] != "push"
        or item["head_branch"] != branch
        or item["head_sha"] != sha
        or item["status"] != "completed"
        or item["conclusion"] != "success"
    ):
        return False
    jobs = github(
        f"/actions/runs/{int(item['id'])}/attempts/{int(item['run_attempt'])}/jobs"
    )
    return any(
        result["name"] == job
        and result["status"] == "completed"
        and result["conclusion"] == "success"
        for result in jobs["jobs"]
    )


def git_environment():
    # No credentials in remotes, argv, persisted Git config or error output.
    auth = base64.b64encode(f"x-access-token:{token()}".encode()).decode()
    return dict(
        os.environ,
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_TERMINAL_PROMPT="0",
        GIT_CONFIG_COUNT="1",
        GIT_CONFIG_KEY_0="http.https://github.com/.extraHeader",
        GIT_CONFIG_VALUE_0=f"Authorization: Basic {auth}",
    )


def fetch(sha):
    env = git_environment()
    if not SOURCE.exists():
        run("git", "init", "--bare", "--initial-branch=range-release", SOURCE, env=env)
    git = (
        "git",
        "-C",
        SOURCE,
        "-c",
        "http.followRedirects=false",
        "-c",
        "fetch.fsckObjects=true",
    )
    ref = "refs/heads/range-release"
    run(*git, "fetch", "--no-tags", REMOTE, f"{ref}:{ref}", env=env, timeout=300)
    if run(*git, "rev-parse", ref, env=env) != sha:
        raise ValueError("Release changed during fetch")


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
    flake = f"git+{SOURCE.as_uri()}?ref=range-release&rev={sha}"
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
