"""Offline routing and lifecycle tests. No model, Azure, or GitHub accounts required."""
import concurrent.futures
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Compute"))
import service
import transport


def machine(name, **changes):
    row = dict(name=name, online=True, cpu=20., memory=35., slots=4, running=0,
               agents=["claude"], projects=["example"])
    row.update(changes)
    return row


class Routing(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        cfg = dict(name="laptop", slots=2, agents={"claude": "cli"}, projects={"example": {}},
                   cpu_limit=94, memory_limit=92, peers={"studio": ""})
        with patch.object(service, "ROOT", Path(self.root.name)), patch.object(
                service, "usage", return_value=dict(cpu=10, memory=20, disk_gb=100)):
            self.svc = service.Service(cfg, Mock())
        self.task = dict(op="dispatch", project="example", agent="claude", role="lead",
                         task="Create two unit tests", request_id=str(uuid.uuid4()))

    def test_placement_and_pressure(self):
        hosts = [{"name": "down", "online": False}, machine("busy", running=4),
                 machine("wrong", projects=["other"]), machine("unavailable", paused=True),
                 machine("pending", queued=4), machine("studio", cpu=40)]
        self.assertEqual("studio", service.select(hosts, self.task))
        with self.assertRaises(ValueError):
            service.select(hosts, dict(self.task, agent="codex"))
        for counter, value in [("cpu", 97), ("memory", 94), ("disk_gb", 1)]:
            with patch.dict(self.svc.metrics, {counter:value}):
                self.assertFalse(self.svc.worker.can_start())

    def test_dropped_ack_and_conflicting_reuse(self):
        self.svc.overview = Mock(return_value={"machines":[machine("studio")]})
        self.svc.target = Mock(side_effect=ConnectionError)
        with self.assertRaises(ConnectionError):
            self.svc.dispatch("auto", self.task)
        self.svc.overview = Mock(return_value={"machines":[machine("laptop")]})
        self.svc.target = lambda target, request: target
        self.assertEqual(self.svc.dispatch("auto", self.task), "studio")
        with self.assertRaises(ValueError):
            self.svc.dispatch("auto", dict(self.task, task="changed"))

    def test_concurrent_retry(self):
        self.svc.overview = Mock(return_value={"machines":[machine("studio")]})
        self.svc.target = lambda target, request: target
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            placements = list(pool.map(lambda _: self.svc.dispatch("auto", self.task), range(20)))
        self.assertEqual(set(placements), {"studio"})

    def test_mobile_has_no_publishing_or_administration(self):
        for op in ("patch", "pr", "shell", "verify", "enroll", "start", "forget", "project"):
            with self.assertRaises(ValueError):
                self.svc.route({"op":op, "id":"example", "_mobile":True})
        for extra in (dict(argv="command"), dict(task=""), dict(base="a"*40), dict(task="x"*9000)):
            with self.assertRaises(ValueError):
                service.validate(dict(self.task, **extra), True)
        service.validate(dict(self.task), True)

    def test_no_recursive_relay_calls(self):
        with self.assertRaises(ValueError):
            self.svc.execute(dict(self.task, machine="studio"))
        self.svc.worker.handle.assert_not_called()

    def test_bounded_message(self):
        left, right = socket.socketpair()
        with left, right:
            transport.send(left, self.task)
            self.assertEqual(self.task, transport.recv(right))
            transport.send(left, {"oversize": "abc"})
            with self.assertRaises(ValueError):
                transport.recv(right, limit=2)

    def test_azure_provisioning_receives_public_artifacts_only(self):
        from argparse import Namespace
        import enrollment
        root = Path(self.root.name)
        (root / "relay.pub").write_text("public SSH key")
        (root / "node.crt").write_text("public cert")
        (root / "node.key").write_text("private marker")
        opts = Namespace(host="desk.example.net", admin=None, azure=("group","server"),
                         remove=False, mobile_port=18895)
        def invoke(args, **kwargs):
            self.assertEqual(args[:4], ["az", "vm", "run-command", "invoke"])
            self.assertIn("RunShellScript", args)
            body = Path(args[args.index("--scripts")+1][1:]).read_text()
            self.assertIn("public SSH key", body)
            self.assertNotIn("private marker", body)
            self.assertIn("public cert", body)
            return "Enable succeeded: \n[stdout]\nPDHOST ssh-ed25519 abcd\n[stderr]\n"
        cfg = {"name":"studio"}
        with patch.object(enrollment, "KEYS", root), patch.object(enrollment, "save"), patch.object(
                enrollment.subprocess, "check_output", side_effect=invoke):
            self.assertTrue(enrollment.enroll(cfg, opts)["enrolled"])
        self.assertEqual(cfg["mobile_port"], 18895)
        self.assertEqual((root / "known_hosts").read_text(), "desk.example.net ssh-ed25519 abcd\n")


if __name__ == "__main__":
    unittest.main()
