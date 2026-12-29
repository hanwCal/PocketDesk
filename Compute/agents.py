"""Non-interactive, bounded Claude Code and Codex jobs. Never invoke a shell."""
import contextlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time
import uuid


def environment():
    # CLI credentials come from each provider's own login on this Mac.
    return {k: os.environ[k] for k in ("HOME", "USER", "LOGNAME", "PATH", "TMPDIR",
                                       "LANG", "LC_ALL") if k in os.environ}


def invocation(path, agent, session, planning, budget, restricted, repo, temp):
    if agent == "codex":
        # The default workspace-write sandbox can read unrelated files. A named
        # filesystem profile permits reading only system tools and this checkout.
        permissions = {":minimal": "read", ":workspace_roots": "read" if planning else "write",
                       "/opt/homebrew": "read", "/Library/Developer": "read",
                       "/Applications/Xcode.app": "read", str(repo): "read", str(temp): "write",
                       str(path): "read", str(Path(path).resolve()): "read"}
        paths = ", ".join(json.dumps(k) + "=" + json.dumps(v) for k, v in permissions.items())
        args = [str(Path(path).resolve()), "exec", "--strict-config", "--ignore-user-config", "--ignore-rules",
                "-c", 'approval_policy="never"', "-c", 'default_permissions="pocketdesk"',
                "-c", "permissions.pocketdesk.filesystem={" + paths + "}",
                "-c", "permissions.pocketdesk.network.enabled=false", "--json"]
        if session:
            args += ["resume", session]
        return args + ["-"]
    if agent != "claude":
        raise ValueError("Unsupported agent")
    # Restricted mode confines file tools and ignores project and user settings.
    # Never fall back to an unsandboxed shell if the platform sandbox is missing.
    settings = {"sandbox": {
        "enabled": True, "failIfUnavailable": True, "allowUnsandboxedCommands": False,
        "network": {"allowedDomains": []},
        "filesystem": {"denyRead": restricted + ["~/.ssh", "~/.aws", "~/.azure",
                                     "~/.config", "~/.codex", "~/.claude", "~/.npmrc",
                                     "~/.gitconfig", "~/.claude.json", "~/Library/Keychains"]}}}
    args = [path, "-p", "--restricted", "--strict-mcp-config",
            "--settings", json.dumps(settings), "--permission-prompts", "none",
            "--permission-mode", "dontAsk" if planning else "acceptEdits",
            "--tools", "Read,Grep,Glob" if planning else "Read,Grep,Glob,Edit,Write,Bash",
            "--max-budget-usd", str(budget), "--output-format", "stream-json", "--verbose"]
    if session:
        args += ["--resume", session]
    return args


def safe_log(line):
    line = re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', line)
    line = re.sub(r'(?i)(bearer\s+|(?:api[_-]?key|password|token|secret)\s*[=:]\s*)[^\s]+',
                  r'\1[redacted]', line)
    return re.sub(r'\b(?:gh[opsu]_|github_pat_|sk-)[\w-]{15,}', '[redacted]', line)


class Events:
    """Store progress and replies, excluding raw tool calls, transcripts and environment."""
    def __init__(self, log, remember):
        self.log, self.remember = log, remember
        self.answer = ""
        self.error = None

    def parse(self, line):
        try:
            event = json.loads(line)
        except (ValueError, RecursionError):
            if line.strip():
                self.log(line.strip()[:1000])
            return
        if not isinstance(event, dict):
            return
        kind = event.get("type")
        session = event.get("session_id") or event.get("thread_id")
        if session:
            with contextlib.suppress(ValueError):
                self.remember(str(uuid.UUID(str(session))))
        if kind == "assistant":
            for part in event["message"]["content"]:
                if part.get("type") == "text":
                    self.answer = part["text"]
                    self.log(self.answer)
                if part.get("type") == "tool_use":
                    self.log("Using " + part["name"])
        elif kind == "result":
            if event.get("is_error"):
                self.error = str(event.get("result") or event.get("errors") or event.get("subtype"))
            elif event.get("result") and self.answer != event["result"]:
                self.answer = event["result"]
                self.log(self.answer)
        elif kind == "item.completed" and event["item"].get("type") == "agent_message":
            self.answer = event["item"]["text"]
            self.log(self.answer)
        elif kind in ("item.started", "item.completed"):
            self.log(event["item"]["type"].replace("_", " ").capitalize() +
                     (" started" if kind == "item.started" else " finished"))
        elif kind == "turn.failed":
            self.error = str(event.get("error", "Agent failed"))
        elif kind in ("error", "rate_limit_event") and event.get("message"):
            self.log(str(event["message"]))


def _terminate(pid):
    try:
        os.killpg(pid, signal.SIGTERM)
        time.sleep(.3)
        os.killpg(pid, signal.SIGKILL)
    except PermissionError:
        # Some sandboxes deny group signals after the leader has exited.
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def keep_awake(pid, env):
    if sys.platform == "darwin":
        return subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(pid)],
                                stdin=subprocess.DEVNULL, env=env)


def run(args, prompt, folder, timeout, events, check):
    """Drain agent progress while enforcing deadlines even if stdout goes silent."""
    check()
    end = time.monotonic() + timeout
    env = dict(environment(), TMPDIR=str(folder.parent / "tmp"))
    with tempfile.TemporaryFile() as instructions, selectors.DefaultSelector() as selector:
        instructions.write(prompt.encode())
        instructions.seek(0)
        proc = subprocess.Popen(args, stdin=instructions, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, start_new_session=True, cwd=folder, env=env)
        # A second process sees EOF if the scheduler crashes. Don't leave a paid
        # agent running in a checkout subsequently marked interrupted.
        guard = power = None
        try:
            guard = subprocess.Popen([sys.executable, "-I", str(Path(__file__).resolve()),
                                      str(proc.pid)], stdin=subprocess.PIPE, env=env)
            # macOS can transiently refuse an assertion under memory pressure.
            # Bound it to the agent PID and retry without restarting the job.
            power = keep_awake(proc.pid, env)
            next_retry, failures = time.monotonic() + 1, 0
            selector.register(proc.stdout, selectors.EVENT_READ)
            buffered, count = bytearray(), 0
            while selector.get_map() or proc.poll() is None:
                check()
                if time.monotonic() >= end:
                    raise ValueError("Agent reached the configured time limit")
                if power and power.poll() is not None and time.monotonic() >= next_retry and proc.poll() is None:
                    failures += 1
                    if failures == 2:
                        events.log("Idle sleep prevention unavailable. Retrying. Keep this Mac on power and awake.")
                    power = keep_awake(proc.pid, env)
                    next_retry = time.monotonic() + min(60, 2 ** min(failures, 6))
                if not selector.select(.2):
                    continue
                data = os.read(proc.stdout.fileno(), 65536)
                if not data:
                    selector.unregister(proc.stdout)
                    if buffered:
                        events.parse(buffered.decode(errors="replace"))
                    continue
                count += len(data)
                if count > 128 * 1024 * 1024 or len(buffered) > 8 * 1024 * 1024:
                    raise ValueError("Agent exceeded the output limit")
                parts = (buffered + data).split(b"\n")
                buffered = parts.pop()
                for item in parts:
                    events.parse(item.decode(errors="replace"))
            if events.error:
                raise ValueError(events.error[:1000])
            if proc.returncode or not events.answer.strip():
                raise ValueError("No successful agent reply (exit %s). Check login and CLI version." % proc.returncode)
            return events.answer
        finally:
            _terminate(proc.pid)
            proc.stdout.close()
            proc.wait(timeout=5)
            if guard:
                with contextlib.suppress(BrokenPipeError):
                    guard.stdin.write(b"1")
                    guard.stdin.close()
                guard.wait(timeout=5)
            if power:
                power.terminate()
                power.wait(timeout=5)


if __name__ == "__main__":
    if not sys.stdin.buffer.read(1):
        _terminate(int(sys.argv[1]))
