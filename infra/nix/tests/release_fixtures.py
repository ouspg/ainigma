import os
import subprocess
from urllib.parse import parse_qs, urlsplit


def git(repository, *args):
    return subprocess.check_output(
        ["git", "-C", repository, *args],
        stderr=subprocess.PIPE,
        text=True,
        timeout=10,
        env={
            "PATH": os.environ["PATH"],
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_ALLOW_PROTOCOL": "file",
        },
    ).strip()


def init_repository(path, branch):
    path.mkdir()
    git(path, "init", f"--initial-branch={branch}", "--object-format=sha1")
    git(path, "config", "user.name", "Release Test")
    git(path, "config", "user.email", "release@example.invalid")


def commit(repository, message, path="release.txt", content=None):
    file = repository / path
    file.parent.mkdir(exist_ok=True, parents=True)
    file.write_text(message if content is None else content, encoding="utf-8")
    git(repository, "add", "--", path)
    git(repository, "commit", "-m", message)
    return git(repository, "rev-parse", "HEAD")


class GitHubRelease:
    def __init__(self, branch, revision, workflow, *jobs):
        self.branch = {"name": branch, "protected": True, "commit": {"sha": revision}}
        success = {"status": "completed", "conclusion": "success"}
        self.run = {
            **success,
            "id": 123,
            "run_attempt": 2,
            "path": f".github/workflows/{workflow}",
            "head_branch": branch,
            "head_sha": revision,
            "event": "push",
        }
        self.runs = [self.run]
        self.jobs = [dict(success, name=job) for job in jobs]
        self.responses = {
            f"/branches/{branch}": self.branch,
            f"/actions/workflows/{workflow}/runs": {"workflow_runs": self.runs},
            "/actions/runs/123/attempts/2/jobs": {"jobs": self.jobs},
        }

    def __call__(self, path):
        url = urlsplit(path)
        if "status" in parse_qs(url.query):
            raise AssertionError("Filtering runs by status could hide a pending rerun")
        return self.responses[url.path]

    def approve(self, revision):
        self.branch["commit"]["sha"] = revision
        self.run["head_sha"] = revision
