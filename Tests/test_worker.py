import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Compute"))
import worker

STUB = r'''#!/usr/bin/env python3
import sys, os, time, json
from pathlib import Path
task = sys.stdin.read()
assert "Do not access credentials" in task
assert "GITHUB_TOKEN" not in os.environ
assert not any("bypass" in a for a in sys.argv)
if "--json" in sys.argv:
    assert 'default_permissions="pocketdesk"' in sys.argv and "exec" in sys.argv
    print(json.dumps({"type":"thread.started", "thread_id":"8178e957-71b8-4903-9f18-e2ba4fce0204"}))
else:
    assert "--restricted" in sys.argv and "--max-budget-usd" in sys.argv
    print(json.dumps({"type":"system", "session_id":"37aa107d-725e-48fc-a508-13d90b313ca6"}))
if "Plan only." in task:
    answer = json.dumps({"tasks": ["simulate error" if "failed child" in task else "build alpha", "build beta"]})
elif "Review integrated results" in task:
    assert (Path("alpha").is_file() or "failed child" in task) and Path("beta").is_file()
    assert "8178e957-71b8-4903-9f18-e2ba4fce0204" in sys.argv or "--resume" in sys.argv
    Path("reviewed").write_text("ok")
    answer = "both reviewed"
elif "simulate error" in task:
    print(json.dumps({"type":"result", "is_error":True, "result":"bad status"}))
    sys.exit(0)
elif "wait a while" in task:
    print("Waiting", flush=True)
    time.sleep(60)
elif "resume now" in task:
    assert "--resume" in sys.argv or "resume" in sys.argv
    Path("more").write_text("added")
    answer = "resumed"
else:
    if "delay" in task: time.sleep(.6)
    Path("alpha" if "alpha" in task else "beta").write_text("new file")
    answer = "done"
if "--json" in sys.argv:
    print(json.dumps({"type":"item.completed", "item":{"type":"agent_message", "text":answer}}))
else:
    print(json.dumps({"type":"assistant", "message":{"content":[{"type":"text","text":answer}]}}))
    print(json.dumps({"type":"result", "result":answer, "is_error":False}))
'''


def git(path, *args):
    return subprocess.check_output(["git", "-C", str(path), "-c", "user.name=Test",
                                    "-c", "user.email=test@example.invalid",
                                    "-c", "core.hooksPath=/dev/null", *args]).decode().strip()


class PowerTests(unittest.TestCase):
    def test_transient_rejection(self):
        refused, active = Mock(), Mock()
        refused.poll.return_value = 1
        active.poll.return_value = None
        command = [sys.executable, "-c", "import time;time.sleep(1.6);print('ok')"]
        events = Mock(error=None, answer="ok")
        with tempfile.TemporaryDirectory() as root, patch.object(
                worker.agents, "keep_awake", side_effect=[refused, active]) as hold:
            worker.agents.run(command, "sample", Path(root), 12, events, lambda: None)
        self.assertEqual(hold.call_count, 2)
        self.assertEqual(hold.call_args_list[0].args[0], hold.call_args_list[1].args[0])
        active.terminate.assert_called_once()


class WorkerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="test worker ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.store = self.root / "store"
        stub = self.root / "agent"
        stub.write_text(STUB)
        # Launch the fixture via Python so macOS need not authorize a newly
        # generated executable. Keep the real CLI flags, cwd and stdio.
        make_args = worker.agents.invocation
        mock = patch.object(worker.agents, "invocation", lambda *a: [sys.executable, *make_args(*a)])
        mock.start()
        self.addCleanup(mock.stop)
        power = patch.object(worker.agents, "keep_awake", return_value=None)
        power.start()
        self.addCleanup(power.stop)
        self.source = self.root / "source repo"
        self.source.mkdir()
        git(self.source, "init", "-q")
        (self.source / "original").write_text("untouched")
        git(self.source, "add", "original")
        git(self.source, "commit", "-qm", "initial")
        self.base = git(self.source, "rev-parse", "HEAD")
        (self.source / "original").write_text("dirty")
        self.config = dict(slots=1, agents={k: str(stub) for k in ("claude", "codex")},
                           projects={"test": {"path": str(self.source)}})
        self.worker = worker.Worker(self.store, self.config)
        self.worker.start()
        self.addCleanup(lambda: self.worker.stop())

    def send(self, op, **kwargs):
        return self.worker.handle(dict(op=op, **kwargs))

    def dispatch(self, task, agent="claude", role="worker", **options):
        return self.send("dispatch", request_id=str(uuid.uuid4()), task=task, project="test",
                         agent=agent, role=role, **options)["job"]["id"]

    def wait(self, key, state="completed", target=""):
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            detail = self.send("detail", id=key)
            if detail["job"]["status"] == state and target in detail["log"]:
                return detail
            if detail["job"]["status"] == "failed" and state != "failed":
                self.fail(detail)
            time.sleep(.15)
        self.fail(detail)

    @patch.dict(os.environ, {"GITHUB_TOKEN": "do-not-pass"})
    def test_dispatch_and_followup(self):
        for name in ("claude", "codex"):
            key = self.dispatch("build alpha", name, base=self.base)
            detail = self.wait(key)
            self.assertIn("new file", detail["diff"])
            self.assertNotIn("dirty", detail["diff"])
            self.assertEqual("pocketdesk/" + key, detail["branch"])
            self.assertEqual(self.base, detail["job"]["base"])
            self.assertNotEqual(self.base, detail["job"]["commit"])
            self.send("message", id=key, message="resume now")
            result = self.wait(key)
            self.assertIn("resumed", result["log"])
            exported = self.send("patch", id=key)
            self.assertIn("added", exported["patch"])
            self.assertIn("new file", exported["patch"])
            self.assertEqual(self.base, exported["base"])
            with self.assertRaises(ValueError):
                self.send("pr", id=key)
        self.assertEqual("dirty", (self.source / "original").read_text())
        self.assertFalse((self.source / "alpha").exists())

    def test_one_slot_lead(self):
        key = self.dispatch("build modules", "codex", "lead")
        result = self.wait(key)
        self.assertIn("both reviewed", result["log"])
        self.assertIn("b/reviewed", result["diff"])
        children = [job for job in self.send("overview")["jobs"] if job.get("parent") == key]
        self.assertEqual(2, len(children))
        self.assertTrue(all(job["status"] == "completed" for job in children))

    def test_cancellation_deadline_and_followup(self):
        key = self.dispatch("wait a while")
        self.wait(key, "running", "Waiting")
        other = self.dispatch("build alpha delay")
        self.assertEqual(self.send("detail", id=other)["job"]["status"], "queued")
        self.send("cancel", id=key)
        self.wait(key, "cancelled")
        self.wait(other, "running")
        self.send("message", id=other, message="resume now")
        self.wait(other, target="resumed")
        self.config["timeout"] = 1
        self.wait(self.dispatch("wait a while"), "failed", "time limit")
        self.wait(self.dispatch("simulate error"), "failed", "bad status")

    def test_recovery(self):
        key = self.dispatch("wait a while")
        self.wait(key, "running", "Waiting")
        other = self.dispatch("build beta")
        self.worker.stop()
        self.worker = worker.Worker(self.store, self.config)
        self.worker.start()
        self.wait(key, "interrupted")
        self.wait(other)
        self.send("message", id=key, message="resume now")
        self.wait(key, target="resumed")

    def test_dispatch_idempotency_and_capacity(self):
        self.worker.can_start = lambda: False
        data = dict(task="build beta", agent="codex", project="test", request_id=str(uuid.uuid4()))
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            ids = list(pool.map(lambda _: self.send("dispatch", **data)["job"]["id"], range(8)))
        self.assertEqual(len(set(ids)), 1)
        self.assertEqual(self.send("overview")["running"], 0)
        for update in (dict(task="different"), dict(agent="bad"), dict(project="../"),
                       dict(task="x" * 32001), dict(role="bad"), dict(base="--upload-pack=invalid")):
            with self.assertRaises(ValueError):
                self.send("dispatch", **dict(data, **update))
        self.send("cancel", id=ids[0])
        self.wait(ids[0], "cancelled")

    def test_failed_child_requires_review(self):
        key = self.dispatch("test failed child", "claude", "lead")
        result = self.wait(key, "failed")
        self.assertIn("Child jobs need review", result["log"])
        with self.assertRaises(ValueError):
            self.send("pr", id=key)

    def test_private_paths_and_prior_revisions(self):
        git(self.source, "remote", "add", "origin", "https://github.com/demo/project.git")
        project = dict(self.config["projects"]["test"], github="demo/project")
        repo = worker.checkout.Checkout(self.worker.jobs, "local-fixture")
        repo.setup(project, self.base)
        private = repo.path / ".private"
        private.mkdir()
        (private / "fixture").write_text("do not publish")
        with self.assertRaisesRegex(ValueError, "Private file"):
            repo.commit("test")
        with self.assertRaisesRegex(ValueError, "Private file"):
            repo.diff(self.base)
        # Simulate a bad intermediate revision and subsequent removal. Even if
        # the final snapshot looks clean, publication must stop before network.
        repo.git("commit", "-qm", "intermediate")
        (private / "fixture").unlink()
        (repo.path / "public.txt").write_text("ok")
        repo.git("add", "-A")
        repo.git("commit", "-qm", "later deletion")
        current = repo.head()
        with self.assertRaisesRegex(ValueError, "Private file"):
            repo.publish(project, current, self.base)
        with self.assertRaisesRegex(ValueError, "origin"):
            repo.publish(dict(project, github="demo/unrelated"), current, self.base)
        (repo.path / "public.txt").write_text("password=" + "x" * 30)
        with self.assertRaisesRegex(ValueError, "credential"):
            repo.commit("test")

    def test_manual_pr_handoff_and_project_binding(self):
        git(self.source, "remote", "add", "origin", "git@github.com:demo/project.git")
        project = self.config["projects"]["test"]
        project["github"] = "demo/project"
        key = self.dispatch("build alpha", base=self.base)
        detail = self.wait(key)
        project["github"] = "demo/other"
        with self.assertRaisesRegex(ValueError, "Project changed"):
            self.send("pr", id=key)
        project["github"] = "demo/project"
        real_command = worker.checkout._command
        calls = []
        def offline(args, cwd, **kw):
            if "fetch" in args or "push" in args or args[0] == "gh":
                calls.append(args)
                return "https://github.com/demo/project/pull/1" if "create" in args else ""
            return real_command(args, cwd, **kw)
        with patch.object(worker.checkout, "_command", offline):
            result = self.send("pr", id=key)
        self.assertEqual("https://github.com/demo/project/pull/1", result["pr"])
        self.assertEqual("refs/heads/main", calls[0][-1])
        self.assertIn(detail["job"]["commit"] + ":refs/heads/pocketdesk/" + key, calls[1])
        self.assertIn("--draft", calls[-1])

    def test_invalid_plan(self):
        for invalid in ('{}', '{"tasks":[]}', '{"tasks":"bad"}', '{"tasks":["a","b","c"]}'):
            with self.assertRaises(ValueError):
                worker.plan(invalid, 2)


if __name__ == "__main__":
    unittest.main()
