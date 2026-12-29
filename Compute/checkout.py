"""Trusted git operations outside the coding agent. No changes to source checkouts."""
from pathlib import Path
import re
import subprocess
import tempfile

from agents import environment


def _command(args, cwd, limit=16000, timeout=120, preview=False):
    env = dict(environment(), GIT_TERMINAL_PROMPT="0", GIT_CONFIG_GLOBAL="/dev/null",
               GIT_CONFIG_NOSYSTEM="1", GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1")
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
        try:
            result = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=output,
                                    stderr=errors, env=env, timeout=timeout)
        except subprocess.TimeoutExpired:
            raise ValueError("Source control timed out")
        if result.returncode:
            errors.seek(max(0, errors.tell() - 500))
            raise ValueError("Source control failed. " + errors.read().decode(errors="replace").strip())
        if output.tell() > limit and not preview:
            raise ValueError("Result exceeds export limit. Review the checkout on the worker.")
        output.seek(0)
        return output.read(limit).decode(errors="replace")


_PRIVATE_PATH = re.compile(
    r"(?:^|/)(?:\.env(?:\..*)?|\.private|\.ssh|\.aws|\.azure|\.npmrc|\.netrc|"
    r"\.pypirc|id_(?:rsa|ecdsa|ed25519)|pair\.json|credentials(?:\.json)?|"
    r"[^/]+\.(?:key|pem|p8|p12|pfx|mobileprovision|keychain|keystore))($|/)", re.I)
_PRIVATE_CONTENT = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:github_pat_|gh[opusr]_|sk-)[A-Za-z0-9_-]{16,}|"
    r"AKIA[A-Z0-9]{16}|https?://[^/@\s]+:[^/@\s]+@|"
    r"(?:access[_-]?token|api[_-]?key|password|secret)\s*[:=]\s*['\"]?[\w/+.=-]{16,}", re.I)


def _check_text(diff):
    for line in diff.splitlines():
        if line.startswith("+") and _PRIVATE_CONTENT.search(line):
            raise ValueError("Possible credential in changes. Review the checkout on the worker.")


def source(repo, base):
    path = Path(repo["path"]).resolve(strict=True)
    if not path.is_dir() or not (path / ".git").exists():
        raise ValueError("Registered project must be a Git checkout")
    if not base and repo.get("github"):
        _, target, url = _github(repo)
        base = _command(["git", "-c", "credential.helper=!gh auth git-credential",
                         "ls-remote", "--exit-code", url, "refs/heads/" + target],
                        path, timeout=10).split()[0]
    sha = base or _command(["git", "rev-parse", "--verify", "HEAD^{commit}"], path).strip()
    if not isinstance(sha, str) or not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Expected a full lowercase Git commit id")
    return sha


def _github(repo):
    name, base = repo.get("github", ""), repo.get("base", "main")
    if not (re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*", name)
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._/-]*", base) and ".." not in base):
        raise ValueError("This project needs an approved GitHub repository and base branch")
    origin = _command(["git", "config", "--local", "--get", "remote.origin.url"],
                      Path(repo["path"]).resolve(strict=True)).strip()
    if not re.fullmatch(r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)" +
                        re.escape(name) + r"(?:\.git)?", origin, re.I):
        raise ValueError("Project origin does not match its approved GitHub repository")
    return name, base, "https://github.com/" + name + ".git"


class Checkout:
    # Use independent object storage and refs. The source checkout is never a push target.
    def __init__(self, jobs, job_id):
        self.root = jobs / job_id
        self.path = self.root / "src"
        self.gitdir = self.root / "repo"
        self.branch = "pocketdesk/" + job_id

    def git(self, *args, **options):
        args = ["git", "--git-dir=" + str(self.gitdir), "--work-tree=" + str(self.path),
                "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                "-c", "user.name=PocketDesk Worker", "-c", "user.email=worker@example.invalid",
                "-c", "credential.helper=!gh auth git-credential", *args]
        return _command(args, self.path, **options)

    def setup(self, project, base):
        self.root.mkdir(mode=0o700, exist_ok=True)
        self.path.mkdir(mode=0o700, exist_ok=True)
        if not (self.gitdir / "HEAD").exists():
            _command(["git", "init", "--template=", "--separate-git-dir=" + str(self.gitdir)], self.path)
        flags = ("fetch", "--depth=1", "--no-tags", "--no-recurse-submodules")
        try:
            self.git(*flags, str(Path(project["path"]).resolve(strict=True)), base)
        except ValueError:
            if not project.get("github"):
                raise
            self.git(*flags, _github(project)[2], base)
        self.git("checkout", "--quiet", "-B", self.branch, base)
        if self.head() != base:
            raise ValueError("Unexpected base commit")

    def head(self):
        return self.git("rev-parse", "--verify", "HEAD^{commit}").strip()

    def check_changes(self, *revisions, publishing=False):
        flags = ("diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color")
        paths = self.git(*flags, "--name-only", "-z", *revisions, "--", limit=262144)
        for path in paths.split("\0"):
            if _PRIVATE_PATH.search(path):
                raise ValueError("Private file in changes. Review the checkout on the worker.")
            if publishing and path.lower().startswith((".github/", ".gitmodules")):
                raise ValueError("Automation changes require manual review outside Compute")
        patch = self.git(*flags, "-U0", *revisions, "--", limit=4 * 1024 * 1024)
        _check_text(patch)
        if publishing and re.search(r"^(?:Binary files |new file mode (?:120000|160000))", patch, re.M):
            raise ValueError("Binary files, links and submodules require manual publication")

    def commit(self, job_id):
        self.git("add", "-A", "--", ".")
        self.check_changes("--cached", "HEAD")
        if self.git("write-tree").strip() != self.git("rev-parse", "HEAD^{tree}").strip():
            self.git("commit", "-qm", "Implement PocketDesk task " + job_id)
        return self.head()

    def integrate(self, child, base, commit):
        if commit == base:
            return "No changes"
        self.git("fetch", "--no-tags", "--no-recurse-submodules", str(child.gitdir), commit)
        try:
            self.git("cherry-pick", "--no-edit", base + ".." + commit)
        except ValueError:
            self.git("cherry-pick", "--abort")
            return ("Conflict. Resolve using this child diff.\n" + child.diff(base)[:8000])
        return "Applied " + commit

    def diff(self, base, export=False, head=None):
        if not (self.gitdir / "HEAD").is_file():
            return ""
        args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]
        if export:
            args.extend(["--binary", "--full-index"])
        args += [base] + ([head] if head else []) + ["--"]
        if export:
            self.check_changes(base, head)
            return self.git(*args, limit=4 * 1024 * 1024)
        # Previews must never become an unbounded in-memory diff.
        preview = self.git(*args, limit=24000, preview=True)
        _check_text(preview)
        for line in preview.splitlines():
            if line.startswith("+++ ") and _PRIVATE_PATH.search(line[4:]):
                raise ValueError("Private file in changes. Review on the worker.")
        return preview

    def publish(self, project, commit, base_sha):
        name, target, url = _github(project)
        if commit == base_sha or self.head() != commit:
            raise ValueError("A completed, nonempty snapshot is required")
        # Verify every unpublished revision, including secrets later deleted.
        # The base must already belong to the approved GitHub target branch.
        history = self.git("rev-list", "--reverse", "--parents", base_sha + ".." + commit)
        previous = base_sha
        for row in history.splitlines():
            revision, *parents = row.split()
            if parents != [previous]:
                raise ValueError("Publishing requires linear history from the approved base")
            self.check_changes(previous, revision, publishing=True)
            previous = revision
        if previous != commit:
            raise ValueError("Unexpected revision history")
        self.git("fetch", "--no-tags", "--no-recurse-submodules", url, "refs/heads/" + target)
        self.git("merge-base", "--is-ancestor", base_sha, "FETCH_HEAD")
        self.git("push", url, commit + ":refs/heads/" + self.branch)
        remote = _command(["gh", "pr", "list", "--repo", name, "--head", self.branch,
                           "--base", target, "--state", "open", "--json", "url",
                           "--jq", ".[0].url // empty"], self.root).strip()
        if not remote:
            remote = _command(["gh", "pr", "create", "--draft", "--repo", name,
                               "--base", target, "--head", self.branch,
                               "--title", "PocketDesk job " + self.root.name,
                               "--body", "Automated draft from PocketDesk Compute. Review changes and tests before integration."],
                              self.root).strip()
        if not re.fullmatch("https://github.com/" + re.escape(name) + "/pull/[0-9]+", remote, re.I):
            raise ValueError("Verify the draft PR on GitHub")
        return remote
